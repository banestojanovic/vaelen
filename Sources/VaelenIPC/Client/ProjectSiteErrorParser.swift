import Foundation

public struct ProjectSiteError: Equatable, Sendable {
    public let host: String
    public let timestamp: String?
    public let message: String

    public init(host: String, timestamp: String?, message: String) {
        self.host = host
        self.timestamp = timestamp
        self.message = message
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
}
