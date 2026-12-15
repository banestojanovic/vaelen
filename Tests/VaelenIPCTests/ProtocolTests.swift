import XCTest
@testable import VaelenCore
@testable import VaelenIPC

final class ProtocolTests: XCTestCase {
    func testManagedLogErrorsRetainDistinctWireCodes() throws {
        for code in [IPCErrorCode.logMissing, .logUnreadable, .logUnsafePath] {
            let response = IPCResponse(id: UUID(), error: IPCErrorPayload(code: code, message: "managed log error"))
            let decoded = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
            XCTAssertEqual(decoded.error?.code, code)
        }
    }

    func testProjectObservationSnapshotAndReferenceRoundTrip() throws {
        XCTAssertEqual(VaelenBuildInfo.schemaCompatibilityVersion, 14)
        let snapshotID = UUID()
        let begin = IPCRequest(method: .projectObservationSnapshot)
        let decodedBegin = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(begin))
        XCTAssertEqual(decodedBegin.knownMethod, .projectObservationSnapshot)

        let response = IPCResponse(id: begin.id, result: .projectObservationSnapshot(.init(snapshotID: snapshotID)))
        let decodedResponse = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        guard case .projectObservationSnapshot(let result)? = decodedResponse.result else { return XCTFail("Snapshot token did not decode") }
        XCTAssertEqual(result.snapshotID, snapshotID)

        let report = IPCRequest(method: .projectStatus, params: .projectEnvironment(.init(selector: "project-id", workingDirectory: "/tmp/project", snapshotID: snapshotID)))
        let decodedReport = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(report))
        guard let params = decodedReport.params else { return XCTFail("Snapshot-backed report request did not decode") }
        XCTAssertEqual(try params.decode(ProjectEnvironmentRequest.self).snapshotID, snapshotID)
    }

    func testPHPConfigurationRequestsAndResponsesRoundTrip() throws {
        let settings = PHPSettingsValues(uploadLimitMB: 16, memoryLimitMB: 256, maxExecutionTimeSeconds: 45, maxInputVariables: 2_000, postLimitMB: 17)
        let request = IPCRequest(method: .phpConfigurationUpdate, params: .phpConfigurationUpdate(.init(version: "8.4.23", settings: settings, xdebugEnabled: true)))
        let decodedRequest = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
        XCTAssertEqual(decodedRequest.knownMethod, .phpConfigurationUpdate)
        guard case .phpConfigurationUpdate(let decodedUpdate)? = decodedRequest.params else { return XCTFail("PHP configuration update did not decode") }
        XCTAssertEqual(decodedUpdate.xdebugEnabled, true)
        let configuration = PHPConfigurationResult(defaultSettings: settings, versions: [PHPVersionConfiguration(version: "8.4.23", settings: settings, inheritsDefault: false, cliIniPath: "/managed/cli.ini", fpmIniPath: "/managed/fpm.ini", fpmConfigurationPath: "/instance/php-fpm.conf", fpmRunning: true, xdebugAvailable: true, xdebugEnabled: true)], directory: "/managed/php", affectedVersions: ["8.4.23"])
        let response = IPCResponse(id: request.id, result: .phpConfiguration(configuration))
        let decodedResponse = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        guard case .phpConfiguration(let restored)? = decodedResponse.result else { return XCTFail("PHP configuration response did not decode") }
        XCTAssertEqual(restored, configuration)

        let legacyVersion = try JSONDecoder().decode(PHPVersionConfiguration.self, from: Data(#"{"version":"8.4.23","settings":{"uploadLimitMB":16,"memoryLimitMB":256,"maxExecutionTimeSeconds":45,"maxInputVariables":2000,"postLimitMB":17},"inheritsDefault":false,"cliIniPath":"/managed/cli.ini","fpmIniPath":"/managed/fpm.ini","fpmConfigurationPath":"/instance/php-fpm.conf","fpmRunning":true}"#.utf8))
        XCTAssertFalse(legacyVersion.xdebugAvailable)
        XCTAssertFalse(legacyVersion.xdebugEnabled)
    }

    func testXdebugClientPortFormatUsesPlainInteger() throws {
        let format = PHPSettingsValues.xdebugClientPortFormat
        XCTAssertEqual(format.format(9003), "9003")
        XCTAssertEqual(format.format(65535), "65535")
        XCTAssertEqual(try format.parseStrategy.parse("9003"), 9003)
    }

    func testProjectPHPSelectionRoundTripsThroughJSON() throws {
        let request = IPCRequest(method: .projectPHP, params: .projectPHP(.init(selector: "syncproof", workingDirectory: "/tmp/syncproof", version: "8.4.23")))
        let decoded = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
        XCTAssertEqual(decoded.knownMethod, .projectPHP)
        let response = IPCResponse(id: UUID(), result: .projectPHP(.init(project: .init(id: nil, name: "syncproof", path: "/tmp/syncproof", registration: "linked", availability: "available"), overrideVersion: "8.4.23", defaultVersion: "8.4.23", effectiveVersion: "8.4.23", observedVersion: "8.4.23", available: true)))
        let restored = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        guard case .projectPHP(let selection) = restored.result else { return XCTFail("project PHP response did not decode") }
        XCTAssertEqual(selection.overrideVersion, "8.4.23")
    }

    func testProjectPHPSelectionsRoundTripsThroughJSON() throws {
        XCTAssertEqual(VaelenBuildInfo.schemaCompatibilityVersion, 14)
        let request = IPCRequest(method: .projectPHPSelections)
        let decodedRequest = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
        XCTAssertEqual(decodedRequest.knownMethod, .projectPHPSelections)
        XCTAssertNil(decodedRequest.params)
        let selections = ProjectPHPSelectionsResult(selections: [
            .init(project: .init(id: nil, name: "defaulted", path: "/tmp/defaulted", registration: "linked", availability: "available"), overrideVersion: nil, defaultVersion: "8.4.23", effectiveVersion: "8.4.23", observedVersion: nil, available: true),
            .init(project: .init(id: nil, name: "pinned", path: "/tmp/pinned", registration: "linked", availability: "available"), overrideVersion: "8.3.29", defaultVersion: "8.4.23", effectiveVersion: "8.3.29", observedVersion: nil, available: true),
        ])
        let response = IPCResponse(id: request.id, result: .projectPHPSelections(selections))
        let restored = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        guard case .projectPHPSelections(let result)? = restored.result else { return XCTFail("project.php.selections response did not decode") }
        XCTAssertEqual(result, selections)
    }

    func testObservedRouteListDistinguishesObservedEmptyFromUnavailable() throws {
        let request = IPCRequest(method: .routeObservedList)
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)).knownMethod, .routeObservedList)
        let empty = IPCResponse(id: request.id, result: .routeObservedList(.init(observedRoutes: [])))
        let missing = IPCResponse(id: request.id, result: .routeObservedList(.init(observedRoutes: nil, unavailableReason: "Router is stopped")))
        let decodedEmpty = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(empty))
        let decodedMissing = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(missing))
        guard case .routeObservedList(let observed)? = decodedEmpty.result else { return XCTFail("Observed route list did not decode") }
        XCTAssertEqual(observed.observedRoutes, [])
        guard case .routeObservedList(let unavailable)? = decodedMissing.result else { return XCTFail("Unavailable route list did not decode") }
        XCTAssertNil(unavailable.observedRoutes)
        XCTAssertEqual(unavailable.unavailableReason, "Router is stopped")
    }

    func testLocalProxyRequestsAndObservationsRoundTrip() throws {
        let add = IPCRequest(method: .localProxyAdd, params: .localProxyCreate(.init(hostname: "frontend.test", upstreamURL: "http://127.0.0.1:3000")))
        let restoredRequest = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(add))
        XCTAssertEqual(restoredRequest.knownMethod, .localProxyAdd)
        XCTAssertEqual(try restoredRequest.params?.decode(LocalProxyCreateRequest.self), .init(hostname: "frontend.test", upstreamURL: "http://127.0.0.1:3000"))

        let proxy = LocalProxyWire(routeID: "route-id", hostname: "frontend.test", upstreamURL: "http://127.0.0.1:3000", caddyObservation: .observed, upstreamReachability: .reachable)
        let response = IPCResponse(id: add.id, result: .localProxyList(.init(proxies: [proxy])))
        let restored = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        guard case .localProxyList(let list)? = restored.result else { return XCTFail("local proxy list did not decode") }
        XCTAssertEqual(list.proxies, [proxy])
    }
    func testUnknownProtocolVersionSurvivesEnvelopeDecoding() throws {
        let request = IPCRequest(rawMethod: "core.status", protocolVersion: 2)
        let decoded = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))

        XCTAssertEqual(decoded.protocolVersion, 2)
        XCTAssertEqual(decoded.knownMethod, .status)
    }

    func testUnknownMethodSurvivesEnvelopeDecoding() throws {
        let request = IPCRequest(rawMethod: "project.future", protocolVersion: 1)
        let decoded = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))

        XCTAssertNil(decoded.knownMethod)
        XCTAssertEqual(decoded.method, "project.future")
    }

    func testResponseRequiresExactlyOneResultOrError() throws {
        let id = UUID()
        let invalid = "{\"id\":\"\(id.uuidString)\",\"protocolVersion\":1}"

        XCTAssertThrowsError(try IPCCodec.decode(IPCResponse.self, from: Data(invalid.utf8)))
    }

    func testRequestRoundTripsThroughJSON() throws {
        let request = IPCRequest(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            method: .handshake,
            params: .handshake(HandshakeParams(client: ClientIdentity(name: "val", version: "0.0.1-dev")))
        )

        let data = try IPCCodec.encode(request)
        let decoded = try IPCCodec.decode(IPCRequest.self, from: data)

        XCTAssertEqual(decoded, request)
    }

    func testM13TrustCommandsAreParameterlessAndTyped() throws {
        let trust = IPCRequest(method: .tlsTrustLocalCA)
        let untrust = IPCRequest(method: .tlsRemoveLocalCATrust)
        XCTAssertNil(trust.params)
        XCTAssertNil(untrust.params)

        let status = TLSStatus(state: .trusted, trustObserved: true, ownership: .owned, trustProvenance: .confirmedByVaelen)
        let payload = TLSTrustResult(status: status, operation: .confirmed, message: "confirmed")
        let response = IPCResponse(id: trust.id, result: .tlsTrust(.init(result: payload)))
        let decoded = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        guard case .tlsTrust(let wire)? = decoded.result else { return XCTFail("M13 trust result did not round-trip") }
        XCTAssertEqual(wire.result, payload)
    }

    func testPHPExecRequestCarriesWorkingDirectoryAndArguments() throws {
        let request = IPCRequest(
            method: .phpExec,
            params: .phpExec(PHPExecRequest(version: nil, workingDirectory: "/tmp/fixture with spaces", arguments: ["test.php", "--flag", "value with spaces"]))
        )

        let decoded = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
        let params = try decoded.params?.decode(PHPExecRequest.self)
        XCTAssertEqual(params?.workingDirectory, "/tmp/fixture with spaces")
        XCTAssertEqual(params?.arguments, ["test.php", "--flag", "value with spaces"])
    }

    func testPHPResolveRequestAndResponseRoundTripThroughJSON() throws {
        let request = IPCRequest(method: .phpResolve, params: .phpResolve(.init(workingDirectory: "/Users/test/project")))
        let restoredRequest = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
        XCTAssertEqual(restoredRequest.knownMethod, .phpResolve)
        guard case .phpResolve(let params) = restoredRequest.params else { return XCTFail("PHP resolve params did not decode") }
        XCTAssertEqual(params.workingDirectory, "/Users/test/project")

        let response = IPCResponse(id: UUID(), result: .phpResolve(.init(version: "8.4.23", cliPath: "/managed/php/8.4.23/.vaelen-xdebug/php", projectName: "sample", cliIniPath: "/managed/config/php/versions/8.4.23/cli.ini")))
        let restoredResponse = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        guard case .phpResolve(let result) = restoredResponse.result else { return XCTFail("PHP resolve result did not decode") }
        XCTAssertEqual(result.version, "8.4.23")
        XCTAssertEqual(result.cliPath, "/managed/php/8.4.23/.vaelen-xdebug/php")
        XCTAssertEqual(result.projectName, "sample")
        XCTAssertEqual(result.cliIniPath, "/managed/config/php/versions/8.4.23/cli.ini")
    }

    func testPHPCatalogMethodAndResponseRoundTripThroughJSON() throws {
        let request = IPCRequest(method: .phpCatalog)
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)).knownMethod, .phpCatalog)
        let catalog = PHPRuntimeCatalog(availableVersions: ["8.4.23"], installedVersions: [.init(version: "8.4.23", running: true, isDefault: true)], defaultVersion: "8.4.23", runningVersions: ["8.4.23"])
        let response = IPCResponse(id: request.id, result: .phpCatalog(.init(catalog: catalog)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
        let emptyOperation = IPCResponse(id: request.id, result: .phpOperation(.init(operation: nil)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(emptyOperation)), emptyOperation)
    }

    func testPHPDefaultSetMethodAndCatalogResponseRoundTripThroughJSON() throws {
        let request = IPCRequest(method: .phpDefaultSet, params: .phpVersion(.init(version: "8.4.23")))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)), request)
        let catalog = PHPRuntimeCatalog(availableVersions: ["8.4.23"], installedVersions: [.init(version: "8.4.23", running: true, isDefault: true)], defaultVersion: "8.4.23", runningVersions: ["8.4.23"])
        let response = IPCResponse(id: request.id, result: .phpCatalog(.init(catalog: catalog)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testPortsMethodsAndResponseRoundTripThroughJSON() throws {
        for method in [CoreMethod.portsStatus, .portsInstall, .portsRemove] {
            let request = IPCRequest(method: method)
            let decoded = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
            XCTAssertEqual(decoded.knownMethod, method)
        }
        let response = IPCResponse(id: UUID(), result: .portsStatus(PortsStatusResult(ports: StandardPortsStatus(state: .healthy))))
        let decoded = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        XCTAssertEqual(decoded, response)
    }

    func testMySQLMethodsAndStatusResponseRoundTripThroughJSON() throws {
        for method in [CoreMethod.mysqlVersions, .mysqlInstall, .mysqlUse, .mysqlInitialize, .mysqlStart, .mysqlStop, .mysqlStatus] {
            let request = IPCRequest(method: method)
            XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)).knownMethod, method)
        }
        let status = MySQLStatus(state: .stopped, health: "stopped", installedVersion: "8.4.11", selectedVersion: "8.4.11", pid: nil, port: 13306, socket: "/tmp/mysql.sock", datadir: "/tmp/mysql-data", executablePath: "/tmp/mysqld")
        let response = IPCResponse(id: UUID(), result: .mysqlStatus(MySQLStatusResult(mysql: status)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testMeilisearchMethodsAndStatusResponseRoundTripThroughJSON() throws {
        for method in [CoreMethod.meilisearchInstall, .meilisearchRemove, .meilisearchStart, .meilisearchStop, .meilisearchStatus] {
            let request = IPCRequest(method: method)
            XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)).knownMethod, method)
        }
        let status = MeilisearchStatus(state: .running, health: "healthy", installedVersion: "1.56.0", pid: 42, port: 7700, endpoint: "http://127.0.0.1:7700", dataDirectory: "/tmp/meili/data", executablePath: "/tmp/meili/meilisearch")
        let response = IPCResponse(id: UUID(), result: .meilisearchStatus(MeilisearchStatusResult(meilisearch: status)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testMinIOMethodsAndCredentialStatusRoundTripThroughJSON() throws {
        for method in [CoreMethod.minioInstall, .minioRemove, .minioStart, .minioStop, .minioStatus] {
            let request = IPCRequest(method: method, params: method == .minioInstall || method == .minioRemove ? .phpVersion(.init(version: MinIOModule.defaultVersion)) : nil)
            XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)), request)
        }
        let status = MinIOStatus(state: .running, health: "healthy", installedVersion: MinIOModule.defaultVersion, pid: 42, s3Port: 9000, consolePort: 9001, endpoint: "http://127.0.0.1:9000", consoleURL: "http://127.0.0.1:9001", dataDirectory: "/tmp/minio/data", logPath: "/tmp/minio.log", executablePath: "/tmp/minio/minio", accessKey: "vaelen", secretKey: String(repeating: "a", count: 64))
        let response = IPCResponse(id: UUID(), result: .minioStatus(.init(minio: status)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testStatusResponseRoundTripsThroughJSON() throws {
        let response = IPCResponse(
            id: UUID(),
            result: .status(CoreStatusResponse(
                core: .init(state: .running, version: "0.0.1-dev", pid: 42),
                protocolVersion: 1,
                serviceIssues: ["dns": "external resolver"],
                serviceIntents: ["mysql"]
            ))
        )

        let data = try IPCCodec.encode(response)
        let decoded = try IPCCodec.decode(IPCResponse.self, from: data)

        XCTAssertEqual(decoded, response)
    }

    func testTypedCoreShutdownRequestAndComponentOutcomesRoundTrip() throws {
        let request = IPCRequest(method: .shutdown)
        let restored = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
        XCTAssertEqual(restored.knownMethod, .shutdown)
        let value = CoreShutdownResponse(components: [
            .init(component: "mailpit", succeeded: true, detail: "Stopped."),
            .init(component: "standard-ports-pf", succeeded: false, detail: "No safe provenance.")
        ])
        XCTAssertFalse(value.completed)
        let response = IPCResponse(id: UUID(), result: .shutdown(value))
        guard case .shutdown(let decoded) = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)).result else { return XCTFail("shutdown result did not decode as typed response") }
        XCTAssertEqual(decoded, value)
    }

    func testProjectReconciliationMethodsAndResponsesRoundTripThroughJSON() throws {
        for method in [CoreMethod.projectPlan, .projectActivate] {
            let request = IPCRequest(method: method, params: .projectEnvironment(.init(selector: "syncproof", workingDirectory: "/tmp")))
            XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)).knownMethod, method)
        }
        let identity = ProjectEnvironmentIdentity(project: Project(id: ProjectID(), name: "syncproof", rootPath: CanonicalPath(url: URL(fileURLWithPath: "/tmp/syncproof")), registrationKind: .linked, availability: .available))
        let desired = ProjectDesiredEnvironment(file: .valid, php: "8.4", secureWeb: true, mysql: true, mailpit: true)
        let plan = ProjectReconciliationPlan(identity: identity, desired: desired, observedAt: Date(timeIntervalSince1970: 1), operations: [], state: .satisfied)
        let response = IPCResponse(id: UUID(), result: .projectPlan(.init(plan: plan)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testRouteAssociationRequestAndResponseRoundTripThroughJSON() throws {
        let routeID = RouteID()
        let projectID = ProjectID()
        let request = IPCRequest(method: .routeProjectAssociationAttach, params: .routeAssociation(.init(routeID: routeID, projectID: projectID)))
        let decodedRequest = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
        XCTAssertEqual(decodedRequest, request)

        let route = RouteIntent(route: Route(id: routeID, hostname: "project.test", target: .staticFiles(documentRoot: "/tmp/project"), tls: .disabled), projectID: projectID.rawValue, projectPath: "/tmp/project")
        let response = IPCResponse(id: UUID(), result: .routeAssociation(.init(route: route, state: .associated)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testRouteAddRequestWithProjectPathRoundTripsThroughJSON() throws {
        let projectID = UUID()
        let intent = RouteIntent(route: Route(hostname: "project.test", target: .staticFiles(documentRoot: "/tmp/project"), tls: .disabled), projectID: projectID, projectPath: "/tmp/project")
        let request = IPCRequest(method: .routeAdd, params: .route(intent))
        let decoded = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))

        XCTAssertEqual(decoded.knownMethod, .routeAdd)
        XCTAssertEqual(try decoded.params?.decode(RouteIntent.self), intent)
    }

    func testProjectLogRequestsAndResponsesRoundTripThroughJSON() throws {
        let sources = IPCRequest(method: .logsProjectSources, params: .logsProjectSources(.init(projectPath: "/tmp/shop")))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(sources)), sources)
        let source = IPCRequest(method: .logsProjectSource, params: .logsProjectSource(.init(projectPath: "/tmp/shop", relativePath: "storage/logs/custom.log")))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(source)), source)
        let tail = IPCRequest(method: .logsProjectTail, params: .logsProjectTail(.init(projectPath: "/tmp/shop", relativePath: "storage/logs/laravel.log", lines: 100)))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(tail)), tail)
        let cursor = CoreLogCursor(device: 1, inode: 2, offset: 3)
        let follow = IPCRequest(method: .logsProjectFollow, params: .logsProjectTail(.init(projectPath: "/tmp/shop", relativePath: "storage/logs/laravel.log", lines: 100, cursor: cursor)))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(follow)), follow)
        let managedFollow = IPCRequest(method: .logsFollow, params: .logsTail(.init(id: "caddy", lines: 100, cursor: cursor)))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(managedFollow)), managedFollow)
        let response = IPCResponse(id: UUID(), result: .projectLogs(.init(projectLogs: [CoreLogEntry(id: "project:/tmp/shop:storage/logs/laravel.log", title: "Shop · storage/logs/laravel.log", service: "Project", status: .available, sizeBytes: 20, projectPath: "/tmp/shop", relativePath: "storage/logs/laravel.log")])))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testProjectDevProcessRequestAndResultRoundTripThroughJSON() throws {
        let request = IPCRequest(method: .projectDevProcess, params: .projectDevProcess(.init(selector: "Shop", workingDirectory: "/tmp/shop", command: .queueWorker, action: .start)))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)), request)
        let snapshot = ProjectDevProcessSnapshot(projectName: "Shop", projectPath: "/tmp/shop", command: .queueWorker, commandLine: "php artisan queue:work", workingDirectory: "/tmp/shop", state: .running, output: "worker started")
        let response = IPCResponse(id: UUID(), result: .projectDevProcess(.init(process: snapshot)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testProjectDatabaseActionsAndResultsRoundTripThroughJSON() throws {
        let request = IPCRequest(method: .projectDatabase, params: .projectDatabase(.init(selector: "Shop", workingDirectory: "/tmp/shop", action: .switchDatabase, databaseName: "shop_test", confirmed: true, expectedRevision: "revision")))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)), request)
        let environment = ProjectDatabaseEnvironment(driver: .postgresql, host: "127.0.0.1", port: 15432, database: "shop", username: "shop", passwordConfigured: true, envFilePresent: true, revision: "revision")
        let snapshot = ProjectDatabaseSnapshot(projectName: "Shop", projectPath: "/tmp/shop", environment: environment, serviceInstanceName: "project-db", serviceVersion: "postgresql-18.6", serviceHealth: "healthy", availableDatabases: ["postgres", "shop"])
        let response = IPCResponse(id: UUID(), result: .projectDatabase(.init(snapshot: snapshot, connectionURL: "postgresql://shop:secret@127.0.0.1:15432/shop")))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testProjectEnvironmentFileRequestAndResultRoundTripThroughJSON() throws {
        let request = IPCRequest(method: .projectEnvironmentFile, params: .projectEnvironmentFile(.init(selector: "Shop", workingDirectory: "/tmp/shop", fileAction: .save, contents: "# keep\nAPP_NAME=Shop\n", confirmed: true, expectedRevision: "revision")))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)), request)
        let snapshot = ProjectEnvironmentFileSnapshot(projectName: "Shop", projectPath: "/tmp/shop", contents: "# keep\nAPP_NAME=Shop\n", exampleContents: "# sample\nAPP_NAME=Example\n", revision: "revision")
        let response = IPCResponse(id: UUID(), result: .projectEnvironmentFile(.init(fileSnapshot: snapshot)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }

    func testShutdownRequestStopServicesDefaultsTrueAndRoundTripsFalse() throws {
        let explicit = IPCRequest(method: .shutdown, params: .shutdown(.init(stopServices: false)))
        XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(explicit)), explicit)
        let absent = try IPCCodec.decode(ShutdownRequest.self, from: Data("{}".utf8))
        XCTAssertTrue(absent.stopServices)
        let present = try IPCCodec.decode(ShutdownRequest.self, from: Data(#"{"stopServices":false}"#.utf8))
        XCTAssertFalse(present.stopServices)
    }

    func testPostgreSQLInstallResultAndStatusPackageFlagRoundTrip() throws {
        let response = IPCResponse(id: UUID(), result: .postgresqlInstall(.init(packageIdentifier: "postgresql-18.6")))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
        let status = CoreStatusResponse(core: .init(state: .running, version: "test", pid: 1), protocolVersion: 1, postgresqlPackageInstalled: true)
        XCTAssertEqual(try IPCCodec.decode(CoreStatusResponse.self, from: IPCCodec.encode(status)), status)
        let encoded = try IPCCodec.encode(status)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "postgresqlPackageInstalled")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        XCTAssertFalse(try IPCCodec.decode(CoreStatusResponse.self, from: legacyData).postgresqlPackageInstalled)
    }
}
