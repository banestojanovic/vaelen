public enum PopoverCorePhase: Equatable, Sendable {
    case connecting
    case running
    case unavailable
    case incompatible
}

public enum PopoverTab: Equatable, Sendable {
    case sites
    case services
    case runtimes
}

public enum PopoverCard: Equatable, Sendable {
    case starting
    case coreUnavailable
    case coreIncompatible
    case firstRun
    case sites
    case services
    case runtimes

    public static func resolve(
        core: PopoverCorePhase,
        projectCount: Int? = nil,
        tab: PopoverTab = .sites
    ) -> PopoverCard {
        switch core {
        case .connecting:
            return .starting
        case .unavailable:
            return .coreUnavailable
        case .incompatible:
            return .coreIncompatible
        case .running:
            guard let projectCount, projectCount > 0 else { return .firstRun }
            switch tab {
            case .sites: return .sites
            case .services: return .services
            case .runtimes: return .runtimes
            }
        }
    }
}

public enum PopoverReadiness: Equatable, Sendable {
    case checking
    case ready
    case attention
    case unavailable
}

public enum PopoverFooterStatus {
    public static func title(core: PopoverCorePhase, readiness: PopoverReadiness) -> String {
        switch core {
        case .connecting:
            return "Starting services"
        case .unavailable:
            return "Vaelen Core is not running"
        case .incompatible:
            return "Vaelen Core needs attention"
        case .running:
            switch readiness {
            case .checking: return "Starting services"
            case .ready: return "Services running"
            case .attention: return "Service needs attention"
            case .unavailable: return "Service status unavailable"
            }
        }
    }
}
