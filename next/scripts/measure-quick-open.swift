import Darwin
import Foundation

// Developer-only probe compiled with HazakuraNextCore using -O. It creates two
// synthetic workspaces in a new directory and never removes or overwrites files.
@main struct QuickOpenMeasurement {
    enum Failure: Error { case needsNewFixtureDirectory, unexpectedScan, unexpectedMatches(String) }
    enum Profile: String, CaseIterable { case shallow, deep }

    @MainActor static func main() async {
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("Usage: measure-quick-open NEW_FIXTURE_DIRECTORY\n".utf8))
            exit(2)
        }
        do {
            try await run(at: URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory))
        } catch {
            FileHandle.standardError.write(Data("Quick Open measurement failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor private static func run(at destination: URL) async throws {
        guard destination.withUnsafeFileSystemRepresentation({ path in
            path.map { mkdir($0, 0o700) == 0 } ?? false
        }) else { throw Failure.needsNewFixtureDirectory }
        // The catalog rejects symlinked ancestors; /tmp is an alias on macOS.
        guard let canonical = destination.withUnsafeFileSystemRepresentation({ path in
            path.flatMap { realpath($0, nil) }
        }) else { throw Failure.needsNewFixtureDirectory }
        defer { free(canonical) }
        let root = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
        for profile in Profile.allCases {
            let fixture = root.appending(path: profile.rawValue, directoryHint: .isDirectory)
            try prepareFixture(profile, in: fixture)
            try await measure(profile, at: fixture)
        }
    }

    private static func prepareFixture(_ profile: Profile, in root: URL) throws {
        let files = FileManager.default
        let content = Data("fixture\n".utf8)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        var folder = root
        for index in 0..<8 {
            let number = String(format: "%02d", index)
            if profile == .shallow {
                folder = root.appending(path: "企画資料と下書きの整理用フォルダ\(number)", directoryHint: .isDirectory)
            } else {
                folder = folder.appending(path: "企画\(number)全体構成と節ごとの校正用参考資料の整理アーカイブ保管用フォルダ", directoryHint: .isDirectory)
            }
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            for index in 0..<511 {
                let name = "原稿-\(String(format: "%03d", index)).md"
                try content.write(to: folder.appending(path: name), options: .withoutOverwriting)
            }
        }
    }

    @MainActor private static func measure(_ profile: Profile, at root: URL) async throws {
        let scanStart = ContinuousClock.now
        let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
        let snapshot = try await WorkspaceQuickOpen.scan(root: catalog, at: root)
        let scan = milliseconds(since: scanStart)
        guard snapshot.bookHits.count == 4_088, !snapshot.isPartial else { throw Failure.unexpectedScan }
        print("\(profile.rawValue) scan_ms=\(scan)")

        let queries: [(label: String, query: String, hits: Int, hasMore: Bool)] = [
            ("exact", "原稿-001.md", 8, false),
            ("relative-fallback", "企原", 64, true),
            ("no-match", "企本", 0, false),
        ]
        for sample in queries {
            var durations: [Double] = []
            for run in 0..<31 {
                let start = ContinuousClock.now
                let result = snapshot.matches(sample.query)
                let elapsed = milliseconds(since: start)
                guard result.hits.count == sample.hits, result.hasMore == sample.hasMore else {
                    throw Failure.unexpectedMatches(sample.label)
                }
                if run > 0 { durations.append(elapsed) }
            }
            let sorted = durations.sorted()
            let median = (sorted[14] + sorted[15]) / 2
            print("\(profile.rawValue) \(sample.label) min_ms=\(sorted[0]) median_ms=\(median) max_ms=\(sorted[29])")
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }
}
