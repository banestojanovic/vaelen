import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    func projectDatabase(_ request: ProjectDatabaseRequest) async throws -> ProjectDatabaseResult {
        let project = try await resolveProject(selector: request.selector, workingDirectory: request.workingDirectory)
        guard project.registrationKind == .linked, project.availability == .available else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Link an available project folder before managing its database.")
        }
        let file = ProjectDatabaseEnvironmentFile()
        var environment: ProjectDatabaseEnvironment
        do { environment = try file.inspect(projectRoot: URL(fileURLWithPath: project.rootPath.string, isDirectory: true)) }
        catch { throw IPCErrorPayload(code: .invalidRequest, message: error.localizedDescription) }
        var matchedRecord: ServiceInstanceRecord?
        var serviceHealth: String?
        var serviceUnavailableReason: String?
        var databases: [String]?
        if environment.unavailableReason == nil, let driver = environment.driver, let port = environment.port {
            let kind: ProjectServiceKind = driver == .mysql ? .mysql : .postgresql
            let candidates = try assessedServiceInstanceInventory().entries.map(\.record).filter {
                $0.id.kind == kind && $0.endpoint.portNumbers.first == port
            }
            guard candidates.count <= 1 else {
                let snapshot = ProjectDatabaseSnapshot(projectName: project.name, projectPath: project.rootPath.string, environment: environment, serviceHealth: "ambiguous", availableDatabases: nil)
                return ProjectDatabaseResult(snapshot: snapshot, message: "More than one managed database instance advertises this port.")
            }
            if let record = candidates.first {
                matchedRecord = record
                serviceHealth = projectServiceBindings.assessedHealth(for: record)
                if serviceHealth == "healthy" {
                    do {
                        if driver == .mysql {
                            guard record == mysql?.projectBindingSnapshot().record else { throw IPCErrorPayload(code: .invalidRequest, message: "The MySQL instance identity does not match Vaelen's managed instance.") }
                            databases = try mysql?.databaseNamesForProject()
                        } else {
                            guard let postgresql, try postgresql.status(id: record.id).record == record else { throw IPCErrorPayload(code: .invalidRequest, message: "The PostgreSQL instance identity could not be verified.") }
                            databases = try postgresql.databaseNames(id: record.id)
                        }
                    } catch let payload as IPCErrorPayload { throw payload }
                    catch {
                        serviceHealth = "unavailable"
                        serviceUnavailableReason = error.localizedDescription
                    }
                }
            }
        }
        if request.action == .create {
            guard request.confirmed else { throw IPCErrorPayload(code: .invalidRequest, message: "Creating a database requires confirmation.") }
            guard environment.unavailableReason == nil, serviceHealth == "healthy", let record = matchedRecord, let name = request.databaseName else {
                throw IPCErrorPayload(code: .invalidRequest, message: "A healthy matching managed database instance and a database name are required.")
            }
            do {
                if environment.driver == .mysql {
                    guard let mysql else { throw IPCErrorPayload(code: .invalidRequest, message: "MySQL is unavailable.") }
                    try mysql.createProjectDatabase(named: name)
                }
                else if let postgresql { try postgresql.createDatabase(id: record.id, named: name) }
                else { throw IPCErrorPayload(code: .invalidRequest, message: "PostgreSQL is unavailable.") }
            } catch let payload as IPCErrorPayload { throw payload }
            catch { throw IPCErrorPayload(code: .invalidRequest, message: error.localizedDescription) }
            databases = try? (environment.driver == .mysql ? mysql?.databaseNamesForProject() : postgresql?.databaseNames(id: record.id))
        }
        if request.action == .switchDatabase {
            guard request.confirmed, let name = request.databaseName, let revision = request.expectedRevision else {
                throw IPCErrorPayload(code: .invalidRequest, message: "Switching the project database requires confirmation and a current .env revision.")
            }
            guard environment.unavailableReason == nil, serviceHealth == "healthy", databases?.contains(name) == true else {
                throw IPCErrorPayload(code: .invalidRequest, message: "Choose a database from the healthy matching managed instance before updating .env.")
            }
            do { _ = try file.updateDatabase(projectRoot: URL(fileURLWithPath: project.rootPath.string, isDirectory: true), database: name, expectedRevision: revision) }
            catch { throw IPCErrorPayload(code: .invalidRequest, message: error.localizedDescription) }
            do { environment = try file.inspect(projectRoot: URL(fileURLWithPath: project.rootPath.string, isDirectory: true)) }
            catch { throw IPCErrorPayload(code: .invalidRequest, message: error.localizedDescription) }
        }
        let snapshot = ProjectDatabaseSnapshot(
            projectName: project.name,
            projectPath: project.rootPath.string,
            environment: environment,
            serviceInstanceName: matchedRecord?.id.name.value,
            serviceVersion: matchedRecord?.packageIdentifier,
            serviceHealth: serviceHealth,
            serviceUnavailableReason: serviceUnavailableReason,
            availableDatabases: databases
        )
        var connectionURL: String?
        if request.action == .copyConnection,
           let name = environment.database,
           databases?.contains(name) == true {
            do { connectionURL = try file.connectionURL(projectRoot: URL(fileURLWithPath: project.rootPath.string, isDirectory: true)) }
            catch { throw IPCErrorPayload(code: .invalidRequest, message: error.localizedDescription) }
        }
        let message = request.action == .create ? "Database created." : request.action == .switchDatabase ? "Project .env updated." : nil
        return ProjectDatabaseResult(snapshot: snapshot, connectionURL: connectionURL, message: message)
    }
}
