import Foundation

public enum AppReleaseCheck {
    public struct Release: Decodable {
        public let tagName: String
        public let draft: Bool
        public let prerelease: Bool
        public let htmlURL: URL?

        public init(tagName: String, draft: Bool, prerelease: Bool, htmlURL: URL?) {
            self.tagName = tagName
            self.draft = draft
            self.prerelease = prerelease
            self.htmlURL = htmlURL
        }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft
            case prerelease
            case htmlURL = "html_url"
        }
    }

    public enum Outcome: Equatable {
        case upToDate
        case available(version: String, url: URL?)
        case noPublicRelease
    }

    public static func evaluate(releases: [Release], currentVersion: String) -> Outcome {
        guard let candidate = candidates(in: releases).max(by: { compare($0.version, $1.version) == .orderedAscending }) else {
            return .noPublicRelease
        }
        guard let current = parseVersion(currentVersion) else { return .upToDate }
        let ordering = compare(candidate.version, current.version)
        if ordering == .orderedDescending || (ordering == .orderedSame && current.hasSuffix) {
            return .available(version: candidate.versionText, url: candidate.url)
        }
        return .upToDate
    }

    static func compare(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        if lhs.lexicographicallyPrecedes(rhs) { return .orderedAscending }
        if rhs.lexicographicallyPrecedes(lhs) { return .orderedDescending }
        return .orderedSame
    }

    static func candidates(in releases: [Release]) -> [Candidate] {
        releases.compactMap { release in
            guard !release.draft, !release.prerelease, let version = parseTag(release.tagName) else { return nil }
            return Candidate(version: version, versionText: String(release.tagName.dropFirst()), url: release.htmlURL)
        }
    }

    struct Candidate {
        var version: [Int]
        var versionText: String
        var url: URL?
    }

    static func parseTag(_ tag: String) -> [Int]? {
        guard tag.hasPrefix("v") else { return nil }
        return parseCore(String(tag.dropFirst()))
    }

    static func parseVersion(_ text: String) -> (version: [Int], hasSuffix: Bool)? {
        let suffixFree = text.split(separator: "-", maxSplits: 1).first.map(String.init) ?? text
        guard let version = parseCore(suffixFree) else { return nil }
        return (version, text.contains("-"))
    }

    private static func parseCore(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isNumber), let value = Int(part) else { return nil }
            numbers.append(value)
        }
        return numbers
    }
}
