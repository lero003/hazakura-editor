import Foundation

@main
struct HazakuraNextLayoutProbe {
    @MainActor static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let profile = ReaderProbeCommand.profile(for: arguments) {
            do {
                print(try await ReaderProbeCommand.measure(profile).jsonLine())
            } catch {
                FileHandle.standardError.write(Data("読書用のMarkdown整形を計測できませんでした。\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        if let profile = WorkspaceBookProbeCommand.profile(for: arguments) {
            do {
                print(try await WorkspaceBookProbeCommand.measure(profile).jsonLine())
            } catch {
                let stage = (error as? WorkspaceBookProbeCommand.Failure)?.rawValue ?? "report"
                FileHandle.standardError.write(Data("ワークスペースの章を計測できませんでした（\(stage)）。\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        let tabs = TabProbeCommand.request(for: arguments)
        let resume = TabProbeCommand.resumeRequest(for: arguments)
        if tabs != nil || resume != nil {
            #if DEBUG
            FileHandle.standardError.write(Data("タブ計測はReleaseビルド専用です。\n".utf8))
            exit(2)
            #else
            do {
                if let tabs {
                    print(try await TabProbeCommand.measure(tabs).jsonLine())
                } else if let resume {
                    print(try await TabProbeCommand.measureResume(resume).jsonLine())
                }
            } catch {
                let stage = (error as? TabProbeCommand.Failure)?.rawValue ?? "report"
                FileHandle.standardError.write(Data("非表示のタブ計測を完了できませんでした（\(stage)）。\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
            #endif
        }
        let line: String?
        if LayoutProbeCommand.accepts(arguments) {
            line = try? LayoutProbeCommand.measure(using: TextKitViewportTrial.measure)?.jsonLine()
        } else if let profile = EditingProbeCommand.profile(for: arguments) {
            line = try? EditingProbeCommand.measure(profile)?.jsonLine()
        } else {
            let usage = "Usage: HazakuraNextLayoutProbe --measure | --measure-editing PROFILE | "
                + "--measure-tabs {128k-japanese|2m-japanese} TAB_COUNT (1...8; Release only) | "
                + "--measure-tab-resume {128k-japanese|2m-japanese} {eager|deferred} (8 tabs; Release only) | "
                + "--measure-reader {128k-plain|128k-dense|256k-plain|256k-dense} | "
                + "--measure-workspace-book {9|100}\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(2)
        }
        guard let line else {
            FileHandle.standardError.write(Data("非表示のTextKit 2計測を完了できませんでした。\n".utf8))
            exit(EXIT_FAILURE)
        }
        print(line)
    }
}
