import Darwin
import Foundation
import HazakuraNextCore

/// One fixed-profile trial in the current probe process; never accepts a path or user text.
enum TabProbeCommand {
    static let tabCounts = 1...8
    static let switchRounds = 3

    enum Profile: String, CaseIterable, Encodable, Sendable {
        case smallJapanese = "128k-japanese"
        case limitJapanese = "2m-japanese"

        var byteCount: Int {
            switch self {
            case .smallJapanese: 128 * 1024
            case .limitJapanese: 2 * 1024 * 1024
            }
        }

        private static let bodyLine = "春の川辺で、風に揺れる桜の花びらを見送りました。\n"

        static func header(tabNumber: Int) -> String { "Synthetic tab \(tabNumber)\n" }

        var lineCount: Int { bodyLineCount + 2 }
        var longestLineUTF8Bytes: Int {
            max(Self.header(tabNumber: 1).utf8.count - 1, Self.bodyLine.utf8.count - 1, tailBytes)
        }

        private var bodyByteCount: Int { byteCount - Self.header(tabNumber: 1).utf8.count }
        // Keep a nonempty last line, including when bodyByteCount is a multiple of the line width.
        private var bodyLineCount: Int { (bodyByteCount - 1) / Self.bodyLine.utf8.count }
        private var tailBytes: Int { bodyByteCount - bodyLineCount * Self.bodyLine.utf8.count }

        func fixture(tabNumber: Int) -> Fixture {
            precondition(TabProbeCommand.tabCounts.contains(tabNumber))
            let source = Self.header(tabNumber: tabNumber)
                + String(repeating: Self.bodyLine, count: bodyLineCount)
                + String(repeating: "x", count: tailBytes)
            return Fixture(name: "tab-\(tabNumber).txt", source: source, lineCount: lineCount,
                           longestLineUTF8Bytes: longestLineUTF8Bytes)
        }
    }

    struct Fixture: Equatable {
        let name: String
        let source: String
        let lineCount: Int
        let longestLineUTF8Bytes: Int
    }

    struct Request {
        let profile: Profile
        let tabCount: Int
    }

    static func request(for arguments: [String]) -> Request? {
        guard arguments.count == 3, arguments[0] == "--measure-tabs",
              let profile = Profile(rawValue: arguments[1]),
              let tabCount = Int(arguments[2]), tabCounts.contains(tabCount),
              String(tabCount) == arguments[2] else { return nil }
        return Request(profile: profile, tabCount: tabCount)
    }

    static func isAdmitted(_ source: String) -> Bool {
        source.utf8.count <= SelectedTextFile.byteLimit && EditorSourceAdmission.rejection(for: source) == nil
    }

    enum Failure: String, Error {
        case fixture, readDecode, createInitialViewport, seedPosition, switchExisting, retention, memory, cleanup
    }

    @MainActor
    static func measure(_ request: Request) async throws -> Report {
        let files = try FixtureFiles(tabCount: request.tabCount)
        var needsCleanup = true
        defer { if needsCleanup { files.cleanUp() } }
        try files.prepare(request.profile)

        let trial = autoreleasepool { TextKitTabTrial() }
        let baseline = try MemoryPoint.capture()
        var readTimes: [Double] = []
        var createTimes: [Double] = []
        for (index, url) in files.urls.enumerated() {
            let readStart = ContinuousClock.now
            let file = try await readFile(url)
            readTimes.append(milliseconds(since: readStart))
            try validate(file, profile: request.profile, tabNumber: index + 1)
            createTimes.append(try autoreleasepool { try trial.open(file) })
        }

        var switchTimes: [Double] = []
        if request.tabCount > 1 {
            for _ in 0..<switchRounds {
                for index in files.urls.indices {
                    switchTimes.append(try autoreleasepool { try trial.reveal(index) })
                }
            }
        }
        let (retention, retained) = try withExtendedLifetime(trial) {
            let retention = try trial.retention(verifiedSwitches: switchTimes.count)
            guard retention.snapshots == request.tabCount, retention.mountedEditors == request.tabCount,
                  retention.inactiveEditors == request.tabCount - 1 else { throw Failure.retention }
            return (retention, try MemoryPoint.capture())
        }
        needsCleanup = false
        guard files.cleanUp() else { throw Failure.cleanup }
        return Report(profile: request.profile, tabCount: request.tabCount,
                      sourceUTF8BytesPerTab: request.profile.byteCount, lineCountPerTab: request.profile.lineCount,
                      longestLineUTF8Bytes: request.profile.longestLineUTF8Bytes,
                      timings: .init(readDecode: .init(readTimes), createInitialViewport: .init(createTimes),
                                     switchExisting: .init(switchTimes)),
                      memory: .init(baseline: baseline, retained: retained), retention: retention)
    }

    enum ResumeStrategy: String, CaseIterable, Encodable, Sendable { case eager, deferred }

    struct ResumeRequest {
        let profile: Profile
        let strategy: ResumeStrategy
    }

    static func resumeRequest(for arguments: [String]) -> ResumeRequest? {
        guard arguments.count == 3, arguments[0] == "--measure-tab-resume",
              let profile = Profile(rawValue: arguments[1]),
              let strategy = ResumeStrategy(rawValue: arguments[2]) else { return nil }
        return ResumeRequest(profile: profile, strategy: strategy)
    }

    struct ResumeReport: Encodable {
        let measurementID = "offscreen-tab-resume-v1"
        let profile: Profile
        let strategy: ResumeStrategy
        let snapshotCount: Int
        let initialMountedEditors: Int
        let finalMountedEditors: Int
        let readAllMilliseconds: Double
        let prepareEditorsMilliseconds: Double
        let firstVisits: Samples
        let revisits: Samples
        let initialMemory: MemoryPoint
        let finalMemory: MemoryPoint

        func jsonLine() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }

    @MainActor
    static func measureResume(_ request: ResumeRequest) async throws -> ResumeReport {
        let count = tabCounts.upperBound
        let files = try FixtureFiles(tabCount: count)
        var needsCleanup = true
        defer { if needsCleanup { files.cleanUp() } }
        try files.prepare(request.profile)
        let trial = autoreleasepool { TextKitTabTrial() }
        var snapshots: [SelectedTextFile] = []
        let readStart = ContinuousClock.now
        for (index, url) in files.urls.enumerated() {
            let file = try await readFile(url)
            try validate(file, profile: request.profile, tabNumber: index + 1)
            guard !snapshots.contains(where: { $0.identity == file.identity }) else { throw Failure.retention }
            snapshots.append(file)
        }
        let readAll = milliseconds(since: readStart)

        // Both strategies start and end with the same selected fixture. We move only
        // native view creation, not admission or residency of the disk snapshots.
        let initialCount = request.strategy == .eager ? count : 1
        let prepareStart = ContinuousClock.now
        for index in 0..<initialCount {
            _ = try autoreleasepool { try trial.open(snapshots[index]) }
        }
        if request.strategy == .eager { _ = try autoreleasepool { try trial.reveal(0) } }
        let prepare = milliseconds(since: prepareStart)
        let initiallyMounted = try trial.retention(verifiedSwitches: 0).mountedEditors
        guard initiallyMounted == initialCount else { throw Failure.retention }
        let initialMemory = try MemoryPoint.capture()

        var visits: [Double] = []
        for index in 1..<count {
            let start = ContinuousClock.now
            switch request.strategy {
            case .eager: _ = try autoreleasepool { try trial.reveal(index) }
            case .deferred: _ = try autoreleasepool { try trial.open(snapshots[index]) }
            }
            visits.append(milliseconds(since: start))
        }
        var revisits: [Double] = []
        for _ in 0..<switchRounds {
            for index in 0..<count { revisits.append(try autoreleasepool { try trial.reveal(index) }) }
        }
        let finalMounted = try trial.retention(verifiedSwitches: revisits.count).mountedEditors
        guard finalMounted == count else { throw Failure.retention }
        let finalMemory = try withExtendedLifetime((trial, snapshots)) { try MemoryPoint.capture() }
        needsCleanup = false
        guard files.cleanUp() else { throw Failure.cleanup }
        return ResumeReport(profile: request.profile, strategy: request.strategy, snapshotCount: count,
                            initialMountedEditors: initiallyMounted, finalMountedEditors: finalMounted,
                            readAllMilliseconds: readAll, prepareEditorsMilliseconds: prepare,
                            firstVisits: .init(visits), revisits: .init(revisits),
                            initialMemory: initialMemory, finalMemory: finalMemory)
    }

    private static func readFile(_ url: URL) async throws -> SelectedTextFile {
        do { return try await SelectedTextFile.read(from: url) }
        catch { throw Failure.readDecode }
    }

    private static func validate(_ file: SelectedTextFile, profile: Profile, tabNumber: Int) throws {
        guard file.originalBytes.count == profile.byteCount, file.format.encoding == .utf8,
              file.format.lineEndings == .lf, file.source.hasPrefix(Profile.header(tabNumber: tabNumber))
        else { throw Failure.readDecode }
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    struct Samples: Encodable {
        let samplesMilliseconds: [Double]
        let medianMilliseconds: Double?

        init(_ values: [Double]) {
            samplesMilliseconds = values
            let sorted = values.sorted()
            let middle = sorted.count / 2
            if sorted.isEmpty {
                medianMilliseconds = nil
            } else if sorted.count.isMultiple(of: 2) {
                medianMilliseconds = (sorted[middle - 1] + sorted[middle]) / 2
            } else {
                medianMilliseconds = sorted[middle]
            }
        }

        private enum CodingKeys: String, CodingKey { case count, samplesMilliseconds, medianMilliseconds }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(samplesMilliseconds.count, forKey: .count)
            try container.encode(samplesMilliseconds, forKey: .samplesMilliseconds)
            try container.encode(medianMilliseconds, forKey: .medianMilliseconds)
        }
    }

    struct Timings: Encodable {
        let readDecode: Samples
        let createInitialViewport: Samples
        let switchExisting: Samples
    }

    struct MemoryPoint: Encodable {
        let physicalFootprintBytes: UInt64
        let residentBytes: UInt64

        static func capture() throws -> Self {
            var info = task_vm_info_data_t()
            let capacity = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
            var count = mach_msg_type_number_t(capacity)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            guard result == KERN_SUCCESS, info.phys_footprint > 0, info.resident_size > 0 else { throw Failure.memory }
            return MemoryPoint(physicalFootprintBytes: info.phys_footprint, residentBytes: info.resident_size)
        }
    }

    struct Memory: Encodable {
        let baseline: MemoryPoint
        let retained: MemoryPoint
    }

    struct Retention: Encodable {
        let snapshots: Int
        let mountedEditors: Int
        let inactiveEditors: Int
        let verifiedSwitches: Int
    }

    struct Report: Encodable {
        let measurementID = "offscreen-mounted-textkit2-tabs-v1"
        let profile: Profile
        let tabCount: Int
        let sourceUTF8BytesPerTab: Int
        let lineCountPerTab: Int
        let longestLineUTF8Bytes: Int
        let timings: Timings
        let memory: Memory
        let retention: Retention

        func jsonLine() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }
}

/// mkdtemp gives this process a fresh mode-0700 directory. Delete only the fixed
/// fixture names and this empty directory, never recursively or from CLI input.
private struct FixtureFiles {
    let directory: String
    let urls: [URL]

    init(tabCount: Int) throws {
        // SelectedTextFile rejects symlinked ancestors; macOS may spell the temp root /var/….
        guard let canonical = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation({ path in
            path.flatMap { Darwin.realpath($0, nil) }
        }) else { throw TabProbeCommand.Failure.fixture }
        defer { free(canonical) }
        var template = (String(cString: canonical) + "/hazakura-next-tabs.XXXXXX").utf8CString
        guard let directory = template.withUnsafeMutableBufferPointer({ buffer in
            buffer.baseAddress.flatMap { mkdtemp($0) }.flatMap { String(validatingCString: $0) }
        }) else { throw TabProbeCommand.Failure.fixture }
        self.directory = directory
        let base = URL(filePath: directory, directoryHint: .isDirectory)
        urls = (1...tabCount).map { base.appending(path: "tab-\($0).txt", directoryHint: .notDirectory) }
    }

    // Generate the files before any timed operation; reads are not cold I/O.
    func prepare(_ profile: TabProbeCommand.Profile) throws {
        do {
            for (index, url) in urls.enumerated() {
                try autoreleasepool {
                    let fixture = profile.fixture(tabNumber: index + 1)
                    guard TabProbeCommand.isAdmitted(fixture.source) else { throw TabProbeCommand.Failure.fixture }
                    try Data(fixture.source.utf8).write(to: url, options: .withoutOverwriting)
                }
            }
        } catch { throw TabProbeCommand.Failure.fixture }
    }

    @discardableResult
    func cleanUp() -> Bool {
        for url in urls { _ = unlink(url.path) }
        return rmdir(directory) == 0
    }
}
