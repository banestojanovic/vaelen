import Foundation
import Darwin

public enum ProjectDevProcessCommand: String, Codable, CaseIterable, Sendable {
    case vite
    case queueWorker
    case scheduleWorker
    case reverbServer
    case laravelDev

    public var title: String {
        switch self {
        case .vite: "Vite"
        case .queueWorker: "Queue Worker"
        case .scheduleWorker: "Scheduler"
        case .reverbServer: "Reverb"
        case .laravelDev: "Laravel Dev"
        }
    }

    public var commandLine: String {
        switch self {
        case .vite: "npm run dev"
        case .queueWorker: "php artisan queue:work"
        case .scheduleWorker: "schedule:work"
        case .reverbServer: "reverb:start"
        case .laravelDev: "laravel dev"
        }
    }
}

public enum ProjectDevProcessAction: String, Codable, Sendable {
    case inspect
    case start
    case stop
}

public enum ProjectDevProcessState: String, Codable, Sendable {
    case stopped
    case running
    case exited
    case failed
}

public struct ProjectDevProcessSnapshot: Codable, Equatable, Sendable {
    public let projectName: String
    public let projectPath: String
    public let command: ProjectDevProcessCommand
    public let commandLine: String
    public let workingDirectory: String
    public let state: ProjectDevProcessState
    public let processIdentifier: Int32?
    public let output: String
    public let outputComplete: Bool
    public let exitCode: Int32?
    public let detail: String?

    public init(projectName: String, projectPath: String, command: ProjectDevProcessCommand, commandLine: String, workingDirectory: String, state: ProjectDevProcessState, processIdentifier: Int32? = nil, output: String, outputComplete: Bool = true, exitCode: Int32? = nil, detail: String? = nil) {
        self.projectName = projectName
        self.projectPath = projectPath
        self.command = command
        self.commandLine = commandLine
        self.workingDirectory = workingDirectory
        self.state = state
        self.processIdentifier = processIdentifier
        self.output = output
        self.outputComplete = outputComplete
        self.exitCode = exitCode
        self.detail = detail
    }
}

public enum ProjectDevProcessError: Error, Equatable, Sendable, LocalizedError {
    case unavailable(String)
    case alreadyRunning
    case stopFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let detail): detail
        case .alreadyRunning: "This project command is already running."
        case .stopFailed(let detail): detail
        }
    }
}

final class ProjectDevProcessOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let maximumBytes: Int
    private var bytes = Data()
    private var isComplete = false

    init(maximumBytes: Int = 262_144) {
        self.maximumBytes = maximumBytes
    }

    func append(_ value: Data) {
        lock.lock()
        bytes.append(value)
        if bytes.count > maximumBytes {
            bytes.removeFirst(bytes.count - maximumBytes)
        }
        lock.unlock()
    }

    func finish() {
        lock.lock()
        isComplete = true
        lock.unlock()
    }

    var text: String {
        lock.lock()
        let value = bytes
        lock.unlock()
        return String(decoding: value, as: UTF8.self)
    }

    var complete: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isComplete
    }
}

public final class ProjectDevProcessSession: @unchecked Sendable {
    public let projectID: ProjectID
    public let projectName: String
    public let projectPath: String
    public let command: ProjectDevProcessCommand
    public let commandLine: String
    public let workingDirectory: String
    public let child: OwnedProjectProcess
    private let outputHandle: FileHandle
    private let output: ProjectDevProcessOutput
    private var monitor: Task<Void, Never>?
    private let lock = NSLock()
    private var detail: String?
    private var explicitlyStopped = false

    public init(projectID: ProjectID, projectName: String, projectPath: String, command: ProjectDevProcessCommand, workingDirectory: String, child: OwnedProjectProcess, outputHandle: FileHandle, commandLineOverride: String? = nil) {
        self.projectID = projectID
        self.projectName = projectName
        self.projectPath = projectPath
        self.command = command
        commandLine = commandLineOverride ?? command.commandLine
        self.workingDirectory = workingDirectory
        self.child = child
        self.outputHandle = outputHandle
        let output = ProjectDevProcessOutput()
        self.output = output
        outputHandle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                output.finish()
            }
            else { output.append(data) }
        }
        monitor = Task.detached { [child] in
            while !Task.isCancelled && child.isRunningAndReapedIfExited() {
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    public func snapshot() -> ProjectDevProcessSnapshot {
        let running = child.isRunningAndReapedIfExited()
        lock.lock()
        let failure = detail
        let wasStopped = explicitlyStopped
        lock.unlock()
        let descendantsRemain = child.hasLiveOwnedDescendants
        let state: ProjectDevProcessState = running ? .running : (failure != nil || descendantsRemain ? .failed : wasStopped ? .stopped : child.terminationStatus == 0 ? .exited : .failed)
        let exitCode = running ? nil : child.terminationStatus
        let message = failure ?? (descendantsRemain ? "The command exited but a child process is still running. Stop it before starting another command." : nil)
        return ProjectDevProcessSnapshot(projectName: projectName, projectPath: projectPath, command: command, commandLine: commandLine, workingDirectory: workingDirectory, state: state, processIdentifier: running ? child.processIdentifier : nil, output: output.text, outputComplete: output.complete, exitCode: exitCode, detail: message)
    }

    public func stop() -> Bool {
        monitor?.cancel()
        let stopped = child.terminateAndWait(timeout: 4, signal: SIGTERM)
        lock.lock()
        if stopped {
            explicitlyStopped = true
            detail = nil
        } else {
            detail = "Vaelen could not confirm that the command and its child processes stopped. Retry Stop before starting another command."
        }
        lock.unlock()
        return stopped
    }
}
