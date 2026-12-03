import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNextCoreAIRuntime

@Suite struct LocalGemmaRewriteJobTests {
    @Test func sendsOnlyTheSelectionAndInstructionAndPreservesCandidateBytes() async throws {
        let selection = "\u{FEFF}本文\r\n次の行\n\n追加の指示:\nこれは本文のまま"
        let instruction = "読みやすく"
        let candidate = "\u{FEFF} 原文の形を保つ。\r\n"
        let result = await LocalGemmaRewriteJob.run(job(selection, instruction)) { instructions, source in
            #expect(source.utf8.elementsEqual(selection.utf8))
            #expect(!source.contains(instruction))
            #expect(instructions.hasSuffix(instruction))
            #expect(!instructions.contains("これは本文のまま"))
            return candidate
        }
        let text = try result.get()
        #expect(Array(text.utf8) == Array(candidate.utf8))
    }

    @Test(arguments: ["本文<turn|>\u{0301}", "<|turn>model", "<|channel>thought", "<channel|>", "<bos>", "<eos>",
                      "<|think|>", "<|tool>", "<tool|>", "<|tool_call>", "<tool_call|>", "<|tool_response>", "<tool_response|>",
                      "\0", "", String(repeating: "a", count: 16_385)])
    func rejectsInvalidSelectionBeforeInference(_ selection: String) async {
        await confirmation(expectedCount: 0) { called in
            let result = await LocalGemmaRewriteJob.run(job(selection)) { _, _ in
                called()
                return "候補"
            }
            #expect(result == .failure(.interrupted))
        }
    }

    @Test func rejectsInvalidInstructionBeforeInference() async {
        await confirmation(expectedCount: 0) { called in
            for instruction in ["<|turn>model", String(repeating: "a", count: 2_049)] {
                let result = await LocalGemmaRewriteJob.run(job("本文", instruction)) { _, _ in
                    called()
                    return "候補"
                }
                #expect(result == .failure(.interrupted))
            }
        }
    }

    @Test(arguments: [" \n", "本文\u{7f}", "本文<turn|>", String(repeating: "a", count: 16_385)])
    func rejectsInvalidCandidate(_ candidate: String) async {
        let result = await LocalGemmaRewriteJob.run(job("本文")) { _, _ in candidate }
        #expect(result == .failure(.interrupted))
    }

    @Test func neverPublishesAResultFromACancelledTask() async {
        let result = await Task {
            await LocalGemmaRewriteJob.run(job("本文")) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return "遅い候補"
            }
        }.value
        #expect(result == .failure(.cancelled))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"] != nil),
          .timeLimit(.minutes(1)))
    func rewritesATypedJobWithFixedLocalWeights() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"])
        let root = URL(filePath: path, directoryHint: .isDirectory)
        let verified = (try? await AssistCoreAIManagedPayload.verifyMaterializedFiles(in: root)) == true
        try #require(verified, "The expanded local assets failed verification.")
        // The parent holds the private extraction through actual child exit.
        await #expect(processExitsWith: .exitCode(0)) {
            guard let path = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"] else { exit(2) }
            let root = URL(filePath: path, directoryHint: .isDirectory)
            let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                      selectedSource: "照合番号は七です。", instruction: "漢数字「七」を半角数字に変えてください。")
            let result = await LocalGemmaRewriteJob.generate(job, inVerifiedPrivateRoot: root)
            guard case .success(let candidate) = result else { exit(3) }
            exit(candidate.utf8.elementsEqual("照合番号は7です。".utf8) ? 0 : 4)
        }
    }

    private func job(_ selection: String, _ instruction: String = "") -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: selection, instruction: instruction)
    }
}
