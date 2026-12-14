import Foundation

public enum TerminalCommandLauncher {
    public static func open(command: [String], workingDirectory: URL) throws {
        try launch(commandScript(command: command, workingDirectory: workingDirectory))
    }

    static func commandScript(command: [String], workingDirectory: URL) throws -> String {
        guard !command.isEmpty, !command[0].isEmpty else { throw TerminalCommandError.invalidCommand }
        let body = [
            "cd -- \(shellQuote(workingDirectory.standardizedFileURL.path))",
            "\(command.map(shellQuote).joined(separator: " "))",
            "command_exit_code=$?",
            "printf '\\nCommand finished with status %s. Press Return to close this window.' \"$command_exit_code\"",
            "read -r",
            "rm -f -- \"$0\"",
            "exit \"$command_exit_code\""
        ].joined(separator: "\n")
        return "#!/bin/zsh\n\(body)\n"
    }

    public static func openShell(workingDirectory: URL) throws {
        let body = [
            "cd -- \(shellQuote(workingDirectory.standardizedFileURL.path))",
            "rm -f -- \"$0\"",
            "exec /bin/zsh -l"
        ].joined(separator: "\n")
        try launch(body)
    }

    private static func launch(_ body: String) throws {
        let scriptURL = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-terminal-\(UUID().uuidString).command")
        try Data(body.utf8).write(to: scriptURL, options: .atomic)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", "Terminal", scriptURL.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw TerminalCommandError.terminalLaunchFailed }
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            throw error
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public enum TerminalCommandError: Error {
    case invalidCommand
    case terminalLaunchFailed
}
