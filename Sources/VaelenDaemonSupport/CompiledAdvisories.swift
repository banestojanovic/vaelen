import Foundation
import VaelenIPC

public enum CompiledAdvisories {
    public static func parseCargoAuditJSON(_ data: Data) -> [AdvisoryFinding] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let vulnerabilities = root["vulnerabilities"] as? [String: Any],
              let list = vulnerabilities["list"] as? [[String: Any]] else { return [] }
        var findings: [AdvisoryFinding] = []
        for entry in list {
            let advisory = entry["advisory"] as? [String: Any] ?? [:]
            let package = entry["package"] as? [String: Any] ?? [:]
            let versions = entry["versions"] as? [String: Any] ?? [:]
            let name = package["name"] as? String ?? advisory["package"] as? String ?? ""
            guard !name.isEmpty, let id = advisory["id"] as? String else { continue }
            let patched = (versions["patched"] as? [String] ?? []).map { requirement in
                requirement.trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: ">=", with: "")
                    .replacingOccurrences(of: "=", with: "")
                    .trimmingCharacters(in: .whitespaces)
            }
            findings.append(AdvisoryFinding(
                packageName: name,
                affectedVersion: package["version"] as? String ?? "",
                fixedVersions: patched,
                advisoryID: id,
                title: advisory["title"] as? String ?? id
            ))
        }
        return findings
    }

    public static func parseGovulncheckJSON(_ data: Data) -> [AdvisoryFinding] {
        let objects = concatenatedJSONObjects(data)
        var osvByID: [String: [String: Any]] = [:]
        for object in objects {
            if let osv = object["osv"] as? [String: Any], let id = osv["id"] as? String {
                osvByID[id] = osv
            }
        }
        var findings: [AdvisoryFinding] = []
        var seen: Set<String> = []
        for object in objects {
            guard let finding = object["finding"] as? [String: Any],
                  let id = finding["osv"] as? String,
                  let trace = finding["trace"] as? [[String: Any]],
                  let frame = trace.first,
                  let module = frame["module"] as? String else { continue }
            let key = id + "\n" + module
            guard seen.insert(key).inserted else { continue }
            let osv = osvByID[id]
            let fixed = finding["fixed_version"] as? String
            findings.append(AdvisoryFinding(
                packageName: module,
                affectedVersion: frame["version"] as? String ?? "",
                fixedVersions: fixed.map { [$0] } ?? [],
                advisoryID: id,
                title: osv?["summary"] as? String ?? id
            ))
        }
        return findings
    }

    static func concatenatedJSONObjects(_ data: Data) -> [[String: Any]] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var objects: [[String: Any]] = []
        var depth = 0
        var inString = false
        var escaped = false
        var start: String.Index?
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                continue
            }
            switch character {
            case "\"":
                inString = true
            case "{":
                if depth == 0 { start = index }
                depth += 1
            case "}":
                depth -= 1
                if depth == 0, let objectStart = start {
                    let slice = text[objectStart...index]
                    if let objectData = slice.data(using: .utf8),
                       let object = (try? JSONSerialization.jsonObject(with: objectData)) as? [String: Any] {
                        objects.append(object)
                    }
                    start = nil
                }
            default:
                break
            }
        }
        return objects
    }
}
