import Foundation

@objc public protocol VaelenStandardPortsHelperProtocol {

    func inspectionData(with reply: @escaping (Data?, NSError?) -> Void)

    func installForwarding(with reply: @escaping (Data?, NSError?) -> Void)

    func removeForwarding(acquisition: Data, with reply: @escaping (NSError?) -> Void)

    func inspectTestResolver(with reply: @escaping (Data?, NSError?) -> Void)
    func installTestResolver(port: Int, replacing: Data, with reply: @escaping (Data?, NSError?) -> Void)
    func restoreTestResolver(expected: Data, preimage: Data, with reply: @escaping (NSError?) -> Void)
}

public struct StandardPortsHelperInspection: Codable, Sendable {
    public let anchorContent: String?
    public let pfConfContent: String?
    public let pfEnabled: Bool?
    public let forwardingActive: Bool?
    public init(anchorContent: String?, pfConfContent: String?, pfEnabled: Bool?, forwardingActive: Bool?) { self.anchorContent = anchorContent; self.pfConfContent = pfConfContent; self.pfEnabled = pfEnabled; self.forwardingActive = forwardingActive }
}

public enum StandardPortsPFEnableToken {
    public static func parse(stdout: String, stderr: String) -> String? {
        let pattern = #"(?im)^\s*Token\s*:\s*([0-9]+)\s*$"#
        for text in [stdout, stderr] {
            guard let range = text.range(of: pattern, options: .regularExpression),
                  let tokenRange = text[range].range(of: #"[0-9]+"#, options: .regularExpression) else { continue }
            return String(text[tokenRange])
        }
        return nil
    }
}

public enum StandardPortsHelperError: Int, Error {
    case ownershipMismatch = 100
    case pfFailure = 101
    case filesystemFailure = 102

    public var nsError: NSError {
        NSError(domain: "dev.vaelen.privileged-helper", code: rawValue, userInfo: [NSLocalizedDescriptionKey: description])
    }

    public static func pfCommandFailure(stage: String, terminationStatus: Int32, diagnostic: String) -> NSError {
        let detail = diagnostic.isEmpty ? "no stderr details" : diagnostic
        return NSError(domain: "dev.vaelen.privileged-helper", code: pfFailure.rawValue, userInfo: [NSLocalizedDescriptionKey: "PF operation \(stage) failed (exit \(terminationStatus)): \(detail)"])
    }

    private var description: String {
        switch self {
        case .ownershipMismatch: return "PF state is owned externally; refusing to modify it"
        case .pfFailure: return "pfctl operation failed"
        case .filesystemFailure: return "privileged file operation failed"
        }
    }
}
