

public enum CoreStartupHelperGate {
    @MainActor
    @discardableResult
    public static func run(
        reconcileHelper: () async throws -> Bool,
        startCore: () throws -> Void
    ) async throws -> Bool {
        guard try await reconcileHelper() else { return false }
        try startCore()
        return true
    }
}
