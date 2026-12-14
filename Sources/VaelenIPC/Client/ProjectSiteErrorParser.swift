import Foundation

public struct ProjectSiteError: Equatable, Sendable {
    public let host: String
    public let timestamp: String?
    public let message: String
    public let source: String

    public init(host: String, timestamp: String?, message: String, source: String = "Caddy") {
        self.host = host
        self.timestamp = timestamp
        self.message = message
        self.source = source
    }
}

public enum ProjectSiteErrorParser {
    public static func parse(_ text: String, matchingHosts hosts: Set<String>) -> [ProjectSiteError] {
        let normalizedHosts = Set(hosts.map { $0.lowercased() })
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let data = String(line).data(using: .utf8),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (record["level"] as? String)?.lowercased() == "error",
                  record["logger"] as? String == "http.log.error",
                  let request = record["request"] as? [String: Any],
                  let host = request["host"] as? String,
                  normalizedHosts.contains(host.lowercased()),
                  let message = record["msg"] as? String,
                  !message.isEmpty else { return nil }
            let timestamp = (record["ts"] as? NSNumber).map {
                ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0.doubleValue))
            } ?? record["ts"] as? String
            return ProjectSiteError(host: host, timestamp: timestamp, message: message)
        }
    }

    public static func parseLaravelErrors(_ text: String, host: String) -> [ProjectSiteError] {
        let pattern = #"^\[([^\]]+)\]\s+[^\s]+\.(EMERGENCY|ALERT|CRITICAL|ERROR|WARNING|NOTICE|INFO|DEBUG):\s?(.*)$"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let errorLevels: Set<String> = ["EMERGENCY", "ALERT", "CRITICAL", "ERROR"]
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let string = String(line)
            let range = NSRange(string.startIndex..<string.endIndex, in: string)
            guard let match = expression.firstMatch(in: string, range: range),
                  let timestampRange = Range(match.range(at: 1), in: string),
                  let levelRange = Range(match.range(at: 2), in: string),
                  let messageRange = Range(match.range(at: 3), in: string),
                  errorLevels.contains(String(string[levelRange])) else { return nil }
            var message = String(string[messageRange]).trimmingCharacters(in: .whitespaces)
            if let contextStart = message.range(of: " {\"") {
                message = String(message[..<contextStart.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if message.count > 300 { message = String(message.prefix(300)) }
            guard !message.isEmpty else { return nil }
            return ProjectSiteError(host: host, timestamp: String(string[timestampRange]), message: message, source: "Laravel log")
        }
    }

    public static func mostRecent(_ errors: [ProjectSiteError]) -> ProjectSiteError? {
        guard !errors.isEmpty else { return nil }
        return errors.enumerated().max { lhs, rhs in
            let lhsDate = parsedDate(lhs.element.timestamp)
            let rhsDate = parsedDate(rhs.element.timestamp)
            if let lhsDate, let rhsDate, lhsDate != rhsDate { return lhsDate < rhsDate }
            return lhs.offset < rhs.offset
        }?.element
    }

    private static func parsedDate(_ timestamp: String?) -> Date? {
        guard let timestamp else { return nil }
        if let date = ISO8601DateFormatter().date(from: timestamp) { return date }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: timestamp)
    }
}
