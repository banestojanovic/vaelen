public enum CoreServiceReadiness: Equatable, Sendable {
    case checking
    case ready
    case attention
    case unavailable

    public static func resolve(
        serviceIssues: [String: String],
        requiredReadCount: Int,
        completedReadCount: Int,
        successfulReadCount: Int,
        timedOut: Bool = false
    ) -> CoreServiceReadiness {
        if !serviceIssues.isEmpty { return .attention }
        if timedOut { return .unavailable }
        guard requiredReadCount >= 0, completedReadCount >= requiredReadCount else { return .checking }
        guard successfulReadCount >= requiredReadCount else { return .unavailable }
        return .ready
    }
}
