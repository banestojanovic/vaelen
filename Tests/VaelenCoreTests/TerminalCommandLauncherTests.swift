import Foundation
import XCTest
@testable import VaelenCore

final class TerminalCommandLauncherTests: XCTestCase {
    func testCommandScriptWaitsForReturnThenRemovesItself() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-terminal-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let scriptURL = root.appendingPathComponent("tinker.command")
        let script = try TerminalCommandLauncher.commandScript(command: ["/usr/bin/printf", "fixture output"], workingDirectory: root)
        try Data(script.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()

        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(result.contains("fixture output"))
        XCTAssertTrue(result.contains("Command finished with status 0. Press Return to close this window."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: scriptURL.path))
    }
}
