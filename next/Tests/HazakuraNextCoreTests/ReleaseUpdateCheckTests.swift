import Foundation
@testable import HazakuraNextCore
import Testing

struct ReleaseUpdateCheckTests {
    @Test func semverParsesDirectTagsAndOrdersStableAbovePrerelease() throws {
        let rc6 = try #require(ReleaseUpdateCheck.Version.parse("direct-v5.0.0-rc.6"))
        let rc7 = try #require(ReleaseUpdateCheck.Version.parse("direct-v5.0.0-rc.7"))
        let stable = try #require(ReleaseUpdateCheck.Version.parse("5.0.0"))
        let patch = try #require(ReleaseUpdateCheck.Version.parse("v5.0.1"))
        let minor10 = try #require(ReleaseUpdateCheck.Version.parse("v5.10.0"))
        let minor2 = try #require(ReleaseUpdateCheck.Version.parse("v5.2.0"))

        #expect(rc6 < rc7)
        #expect(rc7 < stable)
        #expect(stable < patch)
        #expect(minor2 < minor10)
    }

    @Test func detectsNewerStableReleaseAndIgnoresDraftsAndPrereleasesForStableUser() throws {
        let json = """
        [
          {
            "tag_name": "direct-v5.1.0-rc.1",
            "name": "5.1.0 RC 1",
            "body": "Preview candidate",
            "html_url": "https://github.com/lero003/hazakura-editor/releases/tag/direct-v5.1.0-rc.1",
            "draft": false,
            "prerelease": true
          },
          {
            "tag_name": "direct-v5.2.0",
            "name": "Draft release",
            "body": "Should be ignored",
            "html_url": "https://github.com/lero003/hazakura-editor/releases/tag/direct-v5.2.0",
            "draft": true,
            "prerelease": false
          },
          {
            "tag_name": "direct-v5.0.1",
            "name": "Hazakura Editor 5.0.1",
            "body": "Bug fixes and typography polish.",
            "html_url": "https://github.com/lero003/hazakura-editor/releases/tag/direct-v5.0.1",
            "draft": false,
            "prerelease": false
          }
        ]
        """
        let outcome = try ReleaseUpdateCheck.evaluate(jsonData: Data(json.utf8), currentVersion: "5.0.0")
        guard case let .updateAvailable(current, latest) = outcome else {
            Issue.record("Expected updateAvailable for 5.0.1")
            return
        }
        #expect(current == "5.0.0")
        #expect(latest.tagName == "direct-v5.0.1")
        #expect(latest.version == ReleaseUpdateCheck.Version(major: 5, minor: 0, patch: 1))
        #expect(latest.releaseNotes == "Bug fixes and typography polish.")
    }

    @Test func stableBeatsPrereleaseAndOffRepoOrHTTPUrlsAreRejected() throws {
        let json = """
        [
          {
            "tag_name": "v9.9.9",
            "name": "Malicious redirect",
            "body": "",
            "html_url": "https://evil.example.com/hazakura-editor/releases/tag/v9.9.9",
            "draft": false,
            "prerelease": false
          },
          {
            "tag_name": "v8.8.8",
            "name": "Insecure scheme",
            "body": "",
            "html_url": "http://github.com/lero003/hazakura-editor/releases/tag/v8.8.8",
            "draft": false,
            "prerelease": false
          },
          {
            "tag_name": "direct-v5.0.0-rc.7",
            "name": "RC 7",
            "body": "",
            "html_url": "https://github.com/lero003/hazakura-editor/releases/tag/direct-v5.0.0-rc.7",
            "draft": false,
            "prerelease": true
          },
          {
            "tag_name": "direct-v5.0.0",
            "name": "5.0.0",
            "body": "Stable",
            "html_url": "https://github.com/lero003/hazakura-editor/releases/tag/direct-v5.0.0",
            "draft": false,
            "prerelease": false
          }
        ]
        """
        let fromRC = try ReleaseUpdateCheck.evaluate(jsonData: Data(json.utf8), currentVersion: "5.0.0-rc.6")
        guard case let .updateAvailable(_, latest) = fromRC else {
            Issue.record("Expected updateAvailable to stable 5.0.0")
            return
        }
        #expect(latest.tagName == "direct-v5.0.0")

        let fromSameStable = try ReleaseUpdateCheck.evaluate(jsonData: Data(json.utf8), currentVersion: "5.0.0")
        guard case let .upToDate(_, latestStable) = fromSameStable else {
            Issue.record("Expected upToDate for 5.0.0")
            return
        }
        #expect(latestStable?.tagName == "direct-v5.0.0")
    }

    @Test func redirectAndReleaseURLAllowlistsEnforceStrictOrigins() throws {
        #expect(ReleaseUpdateCheck.isAllowedRedirectURL(try #require(URL(string: "https://api.github.com/repos/lero003/hazakura-editor/releases"))))
        #expect(!ReleaseUpdateCheck.isAllowedRedirectURL(try #require(URL(string: "http://api.github.com/repos/lero003/hazakura-editor/releases"))))
        #expect(!ReleaseUpdateCheck.isAllowedRedirectURL(try #require(URL(string: "https://example.com/releases"))))

        #expect(ReleaseUpdateCheck.isAllowedReleaseURL(try #require(URL(string: "https://github.com/lero003/hazakura-editor/releases/tag/v5.0.1"))))
        #expect(!ReleaseUpdateCheck.isAllowedReleaseURL(try #require(URL(string: "https://github.com/other/repo/releases/tag/v5.0.1"))))
    }
}
