import Foundation

public enum LaravelEnvironmentEditor {
    public static func merged(contents: String, updates: [(key: String, value: String)]) -> String {
        var lines = contents.components(separatedBy: "\n")
        let hadTrailingNewline = lines.last == ""
        if hadTrailingNewline { lines.removeLast() }
        for update in updates {
            let rendered = "\(update.key)=\(renderedValue(update.value))"
            if let index = lines.firstIndex(where: { existingLine($0, matchesKey: update.key) }) {
                lines[index] = rendered
            } else {
                lines.append(rendered)
            }
        }
        var result = lines.joined(separator: "\n")
        if hadTrailingNewline { result += "\n" }
        return result
    }

    public static func serverUpdates(hostname: String, port: Int) -> [(key: String, value: String)] {
        [("SERVER_HOST", "127.0.0.1"), ("SERVER_PORT", String(port)), ("APP_URL", "https://\(hostname)")]
    }

    public static func reverbUpdates(existing: [String: String]) -> [(key: String, value: String)] {
        var updates: [(key: String, value: String)] = [("REVERB_HOST", "127.0.0.1"), ("REVERB_SCHEME", "http")]
        if let port = existing["REVERB_PORT"], !port.isEmpty {
            updates.append(("VITE_REVERB_HOST", "127.0.0.1"))
            updates.append(("VITE_REVERB_PORT", port))
            updates.append(("VITE_REVERB_SCHEME", "http"))
        }
        return updates
    }

    public static func parseExisting(contents: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in contents.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let separator = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
            var value = String(trimmed[trimmed.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }

    public static func databaseName(forProjectName name: String) -> String {
        var slug = ""
        var pendingUnderscore = false
        for character in name.lowercased() {
            if character.isLetter || character.isNumber {
                if pendingUnderscore, !slug.isEmpty { slug.append("_") }
                pendingUnderscore = false
                slug.append(character)
            } else {
                pendingUnderscore = true
            }
        }
        if slug.isEmpty { slug = "laravel" }
        if let first = slug.first, first.isNumber { slug = "app_" + slug }
        return String(slug.prefix(63))
    }

    public static func postgresURL(port: Int, database: String) -> String {
        "postgres://\(ProcessInfo.processInfo.userName)@127.0.0.1:\(port)/\(database)"
    }

    public static func mysqlURL(port: Int, database: String) -> String {
        "mysql://root@127.0.0.1:\(port)/\(database)"
    }

    public static func redisURL(port: Int) -> String {
        "redis://127.0.0.1:\(port)"
    }

    public static func sqliteURL(absolutePath: String) -> String {
        "sqlite://" + absolutePath
    }

    private static func existingLine(_ line: String, matchesKey key: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("#"), let separator = trimmed.firstIndex(of: "=") else { return false }
        return String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces) == key
    }

    private static func renderedValue(_ value: String) -> String {
        guard value.contains(where: { $0.isWhitespace || $0 == "#" || $0 == "\"" }) else { return value }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

public enum LaravelCommandList {
    public static func parse(_ text: String) -> [String] {
        var commands: [String] = []
        for line in text.components(separatedBy: "\n") {
            guard line.hasPrefix("  "), !line.hasPrefix("   ") else { continue }
            let rest = line.dropFirst(2)
            guard let first = rest.first, first.isLowercase else { continue }
            var name = ""
            for character in rest {
                if character.isLetter || character.isNumber || character == ":" || character == "-" || character == "_" {
                    name.append(character)
                } else { break }
            }
            guard !name.isEmpty, name != "help" else { continue }
            let remainder = rest.dropFirst(name.count)
            guard remainder.hasPrefix("  ") else { continue }
            if !commands.contains(name) { commands.append(name) }
        }
        return commands
    }
}
