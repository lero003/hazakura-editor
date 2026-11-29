import Foundation

@main
struct HazakuraNextLayoutProbe {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let line: String?
        if LayoutProbeCommand.accepts(arguments) {
            line = try? LayoutProbeCommand.measure(using: TextKitViewportTrial.measure)?.jsonLine()
        } else if let profile = EditingProbeCommand.profile(for: arguments) {
            line = try? EditingProbeCommand.measure(profile)?.jsonLine()
        } else {
            FileHandle.standardError.write(Data("Usage: HazakuraNextLayoutProbe --measure | --measure-editing PROFILE\n".utf8))
            exit(2)
        }
        guard let line else {
            FileHandle.standardError.write(Data("非表示のTextKit 2計測を完了できませんでした。\n".utf8))
            exit(EXIT_FAILURE)
        }
        print(line)
    }
}
