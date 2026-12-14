

public enum HelperRegistrationDigestResolution: Equatable, Sendable {
    case useCurrentRegistration
    case approvalRequired
    case reconcile
}

public enum HelperRegistrationDigestPolicy {
    public static func resolve(
        serviceEnabled: Bool,
        serviceRequiresApproval: Bool,
        packagedDigest: String,
        registeredDigest: String?,
        pendingDigest: String?
    ) -> HelperRegistrationDigestResolution {
        let digestMatches = registeredDigest == packagedDigest || pendingDigest == packagedDigest
        if serviceEnabled && digestMatches { return .useCurrentRegistration }
        if serviceRequiresApproval && digestMatches { return .approvalRequired }
        return .reconcile
    }
}
