import Darwin
import Foundation
import HazakuraNextCore

/// One trial of the production Reader projection, using only fixed synthetic Markdown.
enum ReaderProbeCommand {
    enum Profile: String, CaseIterable, Encodable, Sendable {
        case plain128 = "128k-plain"
        case dense128 = "128k-dense"
        case plain256 = "256k-plain"
        case dense256 = "256k-dense"

        func makeSource() -> String {
            let byteCount = switch self {
            case .plain128, .dense128: 128 * 1_024
            case .plain256, .dense256: 256 * 1_024
            }
            let heading = "# 川辺の朝\n\n"
            let (before, after) = switch self {
            case .plain128, .plain256:
                (
                    "朝の川辺を歩くと、風が草の葉を揺らしていました。橋の向こうから通学の足音が聞こえます。岸辺には",
                    "羽の鳥がいて、水面を見つめています。日が差すと、川の流れが少し明るくなりました。\n\n"
                )
            case .dense128, .dense256:
                (
                    """
                    ## 川辺の記録

                    > **朝の風**を感じ、*水音*を聞く。

                    - `橋`で数えた
                    """,
                    """
                    羽の鳥
                    - ~~前日の数~~ではなく**今日の数**

                    | 時刻 | 観察 |
                    | --- | --- |
                    | 朝 | *波紋* |

                    """ + "\n"
                )
            }
            let section = before + "10" + after
            let widerSection = before + "十" + after
            // Use the one-byte-wider spelling to reach the exact size without cutting text or Markdown.
            let (sections, widerSections) = (byteCount - heading.utf8.count)
                .quotientAndRemainder(dividingBy: section.utf8.count)
            return heading + String(repeating: section, count: sections - widerSections)
                + String(repeating: widerSection, count: widerSections)
        }
    }

    enum Failure: Error { case memory }

    struct Report: Encodable {
        enum Outcome: String, Encodable { case rendered, unavailable }

        let profile: Profile
        let sourceUTF8Bytes: Int
        let result: Outcome
        let blockCount: Int
        /// Present only when the production renderer returns `.unavailable`.
        let limit: String?
        /// Includes the production call and its async hop, not fixture creation or JSON encoding.
        let renderMilliseconds: Double
        /// Darwin ru_maxrss is in bytes; includes process startup and fixture creation.
        let peakResidentBytes: Int

        func jsonLine() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }

    static func profile(for arguments: [String]) -> Profile? {
        guard arguments.count == 2, arguments[0] == "--measure-reader" else { return nil }
        return Profile(rawValue: arguments[1])
    }

    static func measure(_ profile: Profile) async throws -> Report {
        let source = profile.makeSource()
        let sourceUTF8Bytes = source.utf8.count
        let start = ContinuousClock.now
        let projection = try await MarkdownPreview.renderForReader(source)
        let elapsed = start.duration(to: .now).components
        let renderMilliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15

        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 else { throw Failure.memory }
        let (result, blockCount, limit): (Report.Outcome, Int, String?) = switch projection {
        case .rendered(let blocks): (.rendered, blocks.count, nil)
        case .unavailable(let reason): (.unavailable, 0, limitName(reason))
        }
        return Report(profile: profile, sourceUTF8Bytes: sourceUTF8Bytes, result: result,
                      blockCount: blockCount, limit: limit, renderMilliseconds: renderMilliseconds,
                      peakResidentBytes: usage.ru_maxrss)
    }

    private static func limitName(_ limit: MarkdownPreview.Limit) -> String {
        switch limit {
        case .inputTooLarge: "inputTooLarge"
        case .tooManyBlocks: "tooManyBlocks"
        case .tooComplex: "tooComplex"
        case .parseFailed: "parseFailed"
        }
    }
}
