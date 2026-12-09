import Foundation

/// Explicit, read-only parser and trust-boundary policy for manual GitHub Releases checks.
package enum ReleaseUpdateCheck {
    package static let apiEndpoint = URL(string: "https://api.github.com/repos/lero003/hazakura-editor/releases?per_page=10")!
    package static let releasesPageURL = URL(string: "https://github.com/lero003/hazakura-editor/releases")!
    package static let allowedAPIHost = "api.github.com"
    package static let allowedReleasePrefix = "https://github.com/lero003/hazakura-editor/releases/"

    package struct Version: Comparable, Sendable, Equatable {
        package let major: Int
        package let minor: Int
        package let patch: Int
        package let prerelease: String?

        package init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
            self.major = major
            self.minor = minor
            self.patch = patch
            self.prerelease = prerelease
        }

        package var isPrerelease: Bool { prerelease != nil }

        package static func parse(_ raw: String) -> Version? {
            var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("direct-") {
                trimmed = String(trimmed.dropFirst("direct-".count))
            }
            if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
                trimmed = String(trimmed.dropFirst())
            }
            guard !trimmed.isEmpty else { return nil }

            let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let coreTokens = parts[0].split(separator: ".", omittingEmptySubsequences: false)
            guard (2...3).contains(coreTokens.count),
                  let major = Int(coreTokens[0]),
                  let minor = Int(coreTokens[1]),
                  major >= 0, minor >= 0 else { return nil }
            let patch: Int
            if coreTokens.count == 3 {
                guard let parsedPatch = Int(coreTokens[2]), parsedPatch >= 0 else { return nil }
                patch = parsedPatch
            } else {
                patch = 0
            }

            let pre: String? = parts.count == 2 && !parts[1].isEmpty ? String(parts[1]) : nil
            return Version(major: major, minor: minor, patch: patch, prerelease: pre)
        }

        package static func < (lhs: Version, rhs: Version) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

            switch (lhs.prerelease, rhs.prerelease) {
            case (nil, nil):
                return false
            case (nil, _?):
                return false // Stable > prerelease
            case (_?, nil):
                return true // Prerelease < stable
            case let (lPre?, rPre?):
                let lTokens = lPre.split(separator: ".", omittingEmptySubsequences: false)
                let rTokens = rPre.split(separator: ".", omittingEmptySubsequences: false)
                for (lTok, rTok) in zip(lTokens, rTokens) {
                    if let lInt = Int(lTok), let rInt = Int(rTok) {
                        if lInt != rInt { return lInt < rInt }
                    } else if Int(lTok) != nil {
                        return true // Numeric identifiers have lower precedence than non-numeric
                    } else if Int(rTok) != nil {
                        return false
                    } else if lTok != rTok {
                        return lTok < rTok
                    }
                }
                return lTokens.count < rTokens.count
            }
        }
    }

    package struct ReleaseInfo: Equatable, Sendable {
        package let tagName: String
        package let version: Version
        package let name: String
        package let releaseNotes: String
        package let htmlURL: URL
        package let isPrerelease: Bool
        package let publishedAt: String?

        package init(
            tagName: String,
            version: Version,
            name: String,
            releaseNotes: String,
            htmlURL: URL,
            isPrerelease: Bool,
            publishedAt: String?
        ) {
            self.tagName = tagName
            self.version = version
            self.name = name
            self.releaseNotes = releaseNotes
            self.htmlURL = htmlURL
            self.isPrerelease = isPrerelease
            self.publishedAt = publishedAt
        }
    }

    package enum Outcome: Equatable, Sendable {
        case upToDate(current: String, latest: ReleaseInfo?)
        case updateAvailable(current: String, latest: ReleaseInfo)
    }

    package enum ParseError: Error, Equatable {
        case invalidJSON
        case invalidCurrentVersion
    }

    private struct GitHubReleaseDTO: Decodable {
        let draft: Bool?
        let prerelease: Bool?
        let tagName: String?
        let name: String?
        let body: String?
        let htmlURL: String?
        let publishedAt: String?

        enum CodingKeys: String, CodingKey {
            case draft
            case prerelease
            case tagName = "tag_name"
            case name
            case body
            case htmlURL = "html_url"
            case publishedAt = "published_at"
        }
    }

    package static func resolveCurrentVersion(
        shortVersion: String,
        build: String? = nil,
        releaseVersion: String? = nil,
        channel: String? = nil
    ) -> String {
        if let explicit = releaseVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty, Version.parse(explicit) != nil {
            return explicit
        }
        let trimmedShort = shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if channel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "rc",
           let parsedShort = Version.parse(trimmedShort), !parsedShort.isPrerelease,
           let rawBuild = build?.trimmingCharacters(in: .whitespacesAndNewlines),
           let buildNumber = Int(rawBuild), buildNumber > 0 {
            return "\(trimmedShort)-rc.\(buildNumber)"
        }
        return trimmedShort
    }

    package static func isAllowedRedirectURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == allowedAPIHost
    }

    package static func isAllowedReleaseURL(_ url: URL) -> Bool {
        guard !url.pathComponents.contains("..") else { return false }
        let standardized = url.standardized
        return standardized.scheme?.lowercased() == "https"
            && standardized.host?.lowercased() == "github.com"
            && standardized.port == nil
            && standardized.absoluteString.hasPrefix(allowedReleasePrefix)
    }

    package static func evaluate(
        jsonData: Data,
        currentVersion: String,
        includesPrereleases: Bool = false
    ) throws -> Outcome {
        guard let currentParsed = Version.parse(currentVersion) else {
            throw ParseError.invalidCurrentVersion
        }
        let entries: [GitHubReleaseDTO]
        do {
            entries = try JSONDecoder().decode([GitHubReleaseDTO].self, from: jsonData)
        } catch {
            throw ParseError.invalidJSON
        }

        let acceptPrerelease = includesPrereleases || currentParsed.isPrerelease
        let candidates: [ReleaseInfo] = entries.compactMap { dto in
            guard dto.draft != true else { return nil }
            let isPre = dto.prerelease == true
            if isPre && !acceptPrerelease { return nil }
            guard let tag = dto.tagName, let parsed = Version.parse(tag),
                  let rawURL = dto.htmlURL, let url = URL(string: rawURL),
                  isAllowedReleaseURL(url) else {
                return nil
            }
            let effectivePre = isPre || parsed.isPrerelease
            if effectivePre && !acceptPrerelease { return nil }

            let title = (dto.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? tag
            let rawNotes = (dto.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let notes = String(rawNotes.prefix(2_000))
            return ReleaseInfo(
                tagName: tag,
                version: parsed,
                name: title,
                releaseNotes: notes,
                htmlURL: url,
                isPrerelease: effectivePre,
                publishedAt: dto.publishedAt
            )
        }

        guard let latest = candidates.max(by: { $0.version < $1.version }) else {
            return .upToDate(current: currentVersion, latest: nil)
        }
        if latest.version > currentParsed {
            return .updateAvailable(current: currentVersion, latest: latest)
        }
        return .upToDate(current: currentVersion, latest: latest)
    }
}
