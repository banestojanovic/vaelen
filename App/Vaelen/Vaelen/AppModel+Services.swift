import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func installMySQL() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(mysql: MySQLStatus(state: .installed, health: "not-initialized", installedVersion: MySQLModule.defaultVersion, selectedVersion: nil, pid: nil, port: 3306, socket: "/fixture/mysql.sock", datadir: "/fixture/mysql-data", executablePath: "/fixture/mysqld"))
            return
        }
#endif
        await performServiceCommand("Installing MySQL…") { client in _ = try await client.mysqlInstall(MySQLModule.defaultVersion); _ = try await client.mysqlUse(MySQLModule.defaultVersion) }
    }
    func installPostgreSQL() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            postgresqlPackageInstalled = true
            return
        }
        await performServiceCommand("Installing PostgreSQL…", service: "postgresql") { client in _ = try await client.postgresqlInstall() }
    }
    func startMySQL() async { await performServiceCommand("Starting MySQL…") { client in let status = try await client.mysqlStatus(); if status.health == "not-initialized" { _ = try await client.mysqlInitialize() }; _ = try await client.mysqlStart() } }
    func stopMySQL() async { await performServiceCommand("Stopping MySQL…") { client in _ = try await client.mysqlStop() } }
    func removeMySQL(_ version: String) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(mysql: MySQLStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, selectedVersion: nil, pid: nil, port: 3306, socket: "/fixture/mysql.sock", datadir: "/fixture/mysql-data", executablePath: "/fixture/mysqld"))
            return
        }
#endif
        await performServiceCommand("Removing MySQL package…") { client in _ = try await client.mysqlRemove(version) }
    }
    func installMailpit() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(mailpit: MailpitStatus(state: .installed, health: "stopped", installedVersion: MailpitModule.defaultVersion, pid: nil, smtpPort: 1025, httpPort: 8025, database: "/fixture/mailpit.db", uiEndpoint: "http://127.0.0.1:8025", executablePath: "/fixture/mailpit"))
            return
        }
#endif
        await performServiceCommand("Installing Mailpit…") { client in _ = try await client.mailpitInstall(MailpitModule.defaultVersion) }
    }
    func installCaddy() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            caddyInstalledVersions = [CaddyModule.defaultVersion]
            caddyPackagesLoaded = true
            return
        }
#endif
        await performServiceCommand("Installing Caddy…") { client in
            let payload = try await client.caddyInstall(CaddyModule.defaultVersion)
            caddyInstalledVersions = payload.installed.map(\.version)
            caddyPackagesLoaded = true
        }
    }
    func mailClient() -> MailpitClient? {
        guard let raw = mailpitStatus?.uiEndpoint, let url = URL(string: raw), url.scheme == "http", url.host == "127.0.0.1", url.port != nil else { return nil }
        return MailpitClient(baseURL: url)
    }

    func refreshMailMessages() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            mailMessages = Self.fixtureMailMessages()
            mailMessageDetails = Self.fixtureMailMessageDetails()
            if let index = settingsFixtureMailMessageIndex, mailMessages.indices.contains(index) {
                mailSelectedMessageID = mailMessages[index].id
            }
            return
        }
#endif
        guard let client = mailClient() else { return }
        mailInboxLoading = true
        mailInboxError = nil
        defer { mailInboxLoading = false }
        do {
            let list = try await client.listMessages(start: 0, limit: 50)
            mailMessages = list.messages
        } catch {
            mailInboxError = "Could not read the Mailpit inbox: \(error.localizedDescription)"
        }
    }

    func mailMessageDetail(id: String) async -> MailpitMessageDetail? {
        if let cached = mailMessageDetails[id] { return cached }
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            let detail = Self.fixtureMailMessageDetails()[id]
            if let detail { mailMessageDetails[id] = detail }
            return detail
        }
#endif
        guard let client = mailClient() else { return nil }
        do {
            let detail = try await client.message(id: id)
            mailMessageDetails[id] = detail
            return detail
        } catch {
            mailInboxError = "Could not read the message: \(error.localizedDescription)"
            return nil
        }
    }

    func deleteMailMessage(id: String) async {
        if isSettingsFixture {
            mailMessages.removeAll { $0.id == id }
            mailMessageDetails[id] = nil
            if mailSelectedMessageID == id { mailSelectedMessageID = nil }
            return
        }
        guard let client = mailClient() else { return }
        do {
            try await client.deleteMessages(ids: [id])
            mailMessageDetails[id] = nil
            if mailSelectedMessageID == id { mailSelectedMessageID = nil }
            await refreshMailMessages()
        } catch {
            mailInboxError = "Could not delete the message: \(error.localizedDescription)"
        }
    }

    func mailAttachmentData(messageID: String, partID: String) async -> Data? {
        if isSettingsFixture { return Data("fixture-attachment".utf8) }
        guard let client = mailClient() else { return nil }
        return try? await client.attachmentData(messageID: messageID, partID: partID)
    }

    func startMailpit() async { await performServiceCommand("Starting Mailpit…") { client in _ = try await client.mailpitStart() } }
    func stopMailpit() async { await performServiceCommand("Stopping Mailpit…") { client in _ = try await client.mailpitStop() } }
    func removeMailpit(_ version: String) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(mailpit: MailpitStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, smtpPort: 1025, httpPort: 8025, database: "/fixture/mailpit.db", uiEndpoint: "http://127.0.0.1:8025", executablePath: "/fixture/mailpit"))
            return
        }
#endif
        await performServiceCommand("Removing Mailpit package…") { client in _ = try await client.mailpitRemove(version) }
    }
    func installMeilisearch() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(meilisearch: MeilisearchStatus(state: .installed, health: "stopped", installedVersion: MeilisearchModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch"))
            return
        }
#endif
        await performServiceCommand("Installing Meilisearch…") { client in _ = try await client.meilisearchInstall(MeilisearchModule.defaultVersion) }
    }
    func startMeilisearch() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(meilisearch: MeilisearchStatus(state: .running, health: "healthy", installedVersion: MeilisearchModule.defaultVersion, pid: 4242, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch"))
            return
        }
#endif
        await performServiceCommand("Starting Meilisearch…") { client in _ = try await client.meilisearchStart() }
    }
    func stopMeilisearch() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(meilisearch: MeilisearchStatus(state: .stopped, health: "stopped", installedVersion: MeilisearchModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch"))
            return
        }
#endif
        await performServiceCommand("Stopping Meilisearch…") { client in _ = try await client.meilisearchStop() }
    }
    func removeMeilisearch(_ version: String) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(meilisearch: MeilisearchStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch"))
            return
        }
#endif
        await performServiceCommand("Removing Meilisearch package…") { client in _ = try await client.meilisearchRemove(version) }
    }
    func installTypesense() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(typesense: TypesenseStatus(state: .installed, health: "stopped", installedVersion: TypesenseModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key"))
            return
        }
#endif
        await performServiceCommand("Installing Typesense…") { client in _ = try await client.typesenseInstall(TypesenseModule.defaultVersion) }
    }
    func startTypesense() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(typesense: TypesenseStatus(state: .running, health: "healthy", installedVersion: TypesenseModule.defaultVersion, pid: 4242, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key"))
            return
        }
#endif
        await performServiceCommand("Starting Typesense…") { client in _ = try await client.typesenseStart() }
    }
    func stopTypesense() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(typesense: TypesenseStatus(state: .stopped, health: "stopped", installedVersion: TypesenseModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key"))
            return
        }
#endif
        await performServiceCommand("Stopping Typesense…") { client in _ = try await client.typesenseStop() }
    }
    func removeTypesense(_ version: String) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(typesense: TypesenseStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key"))
            return
        }
#endif
        await performServiceCommand("Removing Typesense package…") { client in _ = try await client.typesenseRemove(version) }
    }
    func installMongoDB() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }; serviceError = nil; updateFixturePackages(mongoDB: MongoDBStatus(state: .installed, health: "stopped", installedVersion: MongoDBModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")); return }
#endif
        await performServiceCommand("Installing MongoDB…") { client in _ = try await client.mongoDBInstall(MongoDBModule.defaultVersion) }
    }
    func startMongoDB() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }; serviceError = nil; updateFixturePackages(mongoDB: MongoDBStatus(state: .running, health: "healthy", installedVersion: MongoDBModule.defaultVersion, pid: 4242, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")); return }
#endif
        await performServiceCommand("Starting MongoDB…") { client in _ = try await client.mongoDBStart() }
    }
    func stopMongoDB() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }; serviceError = nil; updateFixturePackages(mongoDB: MongoDBStatus(state: .stopped, health: "stopped", installedVersion: MongoDBModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")); return }
#endif
        await performServiceCommand("Stopping MongoDB…") { client in _ = try await client.mongoDBStop() }
    }
    func removeMongoDB(_ version: String) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }; serviceError = nil; updateFixturePackages(mongoDB: MongoDBStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")); return }
#endif
        await performServiceCommand("Removing MongoDB package…") { client in _ = try await client.mongoDBRemove(version) }
    }
    func installMariaDB() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }; serviceError = nil; updateFixturePackages(mariaDB: MariaDBStatus(state: .installed, health: "stopped", installedVersion: MariaDBModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")); return }
#endif
        await performServiceCommand("Installing MariaDB…") { client in _ = try await client.mariaDBInstall(MariaDBModule.defaultVersion) }
    }
    func startMariaDB() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }; serviceError = nil; updateFixturePackages(mariaDB: MariaDBStatus(state: .running, health: "healthy", installedVersion: MariaDBModule.defaultVersion, pid: 4242, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")); return }
#endif
        await performServiceCommand("Starting MariaDB…") { client in _ = try await client.mariaDBStart() }
    }
    func stopMariaDB() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }; serviceError = nil; updateFixturePackages(mariaDB: MariaDBStatus(state: .stopped, health: "stopped", installedVersion: MariaDBModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")); return }
#endif
        await performServiceCommand("Stopping MariaDB…") { client in _ = try await client.mariaDBStop() }
    }
    func removeMariaDB(_ version: String) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }; serviceError = nil; updateFixturePackages(mariaDB: MariaDBStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")); return }
#endif
        await performServiceCommand("Removing MariaDB package…") { client in _ = try await client.mariaDBRemove(version) }
    }
    func installMinIO() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(minio: MinIOStatus(state: .installed, health: "stopped", installedVersion: MinIOModule.defaultVersion, pid: nil, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: "vaelen", secretKey: "fixture-minio-secret"))
            return
        }
#endif
        await performServiceCommand("Building MinIO from source…") { client in _ = try await client.minioInstall(MinIOModule.defaultVersion) }
    }
    func startMinIO() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(minio: MinIOStatus(state: .running, health: "healthy", installedVersion: MinIOModule.defaultVersion, pid: 4242, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: "vaelen", secretKey: "fixture-minio-secret"))
            return
        }
#endif
        await performServiceCommand("Starting MinIO…") { client in _ = try await client.minioStart() }
    }
    func stopMinIO() async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(minio: MinIOStatus(state: .stopped, health: "stopped", installedVersion: MinIOModule.defaultVersion, pid: nil, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: "vaelen", secretKey: "fixture-minio-secret"))
            return
        }
#endif
        await performServiceCommand("Stopping MinIO…") { client in _ = try await client.minioStop() }
    }
    func removeMinIO(_ version: String) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(minio: MinIOStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: "vaelen", secretKey: "fixture-minio-secret"))
            return
        }
#endif
        await performServiceCommand("Removing MinIO package…") { client in _ = try await client.minioRemove(version) }
    }
    func openMailpit() async { guard beginServiceOperation("Opening Mailpit…"), let client else { return }; do { let status = try await client.mailpitStatus(); guard status.state == .running else { throw NSError(domain: "Vaelen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Mailpit is not healthy; start it before opening the UI."]) }; NSWorkspace.shared.open(URL(string: status.uiEndpoint)!); finishServiceOperation() } catch { finishServiceOperation(error: error.localizedDescription) } }
}
