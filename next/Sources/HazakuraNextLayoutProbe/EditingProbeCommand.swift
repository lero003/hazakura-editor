import Darwin
import Foundation

/// An opt-in, one-trial-per-process measurement; no caller-supplied text or files.
enum EditingProbeCommand {
    enum Profile: String, CaseIterable, Sendable {
        case smallShort = "256k-short"
        case smallJapanese = "256k-japanese"
        case smallSingleLine = "256k-single-line"
        case limitShort = "2m-short"
        case limitJapanese = "2m-japanese"
        case limitSingleLine = "2m-single-line"

        func makeSource() -> String {
            let size: Int
            switch self {
            case .smallShort, .smallJapanese, .smallSingleLine: size = 256 * 1024
            case .limitShort, .limitJapanese, .limitSingleLine: size = 2 * 1024 * 1024
            }
            let line: String
            switch self {
            case .smallShort, .limitShort:
                line = "name=synthetic-document; mode=edit; enabled=true; value=0123456\n"
            case .smallJapanese, .limitJapanese:
                line = "春の川辺で、風に揺れる桜の花びらを見送りました。\n"
            case .smallSingleLine, .limitSingleLine:
                return String(repeating: "x", count: size)
            }
            let width = line.utf8.count
            // Leave at least one byte on the last line, even for an exact multiple.
            let fullLines = (size - 1) / width
            return String(repeating: line, count: fullLines) + String(repeating: "x", count: size - fullLines * width)
        }
    }

    struct Sample: Encodable {
        let initialLayoutMicroseconds: Int64
        let editAndLayoutMicroseconds: Int64
        let resizeAndLayoutMicroseconds: Int64
    }

    struct Report: Encodable {
        let profile: String
        let sourceUTF8Bytes: Int
        let lineCount: Int
        let longestLineUTF8Bytes: Int
        let sample: Sample
        /// Darwin ru_maxrss is in bytes; includes process startup and fixture handling.
        let peakResidentBytes: Int

        func jsonLine() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }

    static func profile(for arguments: [String]) -> Profile? {
        guard arguments.count == 2, arguments[0] == "--measure-editing" else { return nil }
        return Profile(rawValue: arguments[1])
    }

    @MainActor
    static func measure(_ profile: Profile) -> Report? {
        let source = profile.makeSource()
        guard let sample = TextKitViewportTrial.measureEditing(source: source) else { return nil }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        guard let longest = lines.map({ $0.utf8.count }).max() else { return nil }
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 else { return nil }
        return Report(profile: profile.rawValue, sourceUTF8Bytes: source.utf8.count,
                      lineCount: lines.count, longestLineUTF8Bytes: longest,
                      sample: sample, peakResidentBytes: usage.ru_maxrss)
    }
}
