import CryptoKit
import Foundation

private func createPrivateDirectory(at url: URL) throws {
    try url.withUnsafeFileSystemRepresentation { path in
        guard let path else { throw POSIXError(.EINVAL) }
        // mkdir fails if the name already exists and sets the mode at creation.
        guard mkdir(path, 0o700) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}

private func makeFixtures() -> [(name: String, bytes: Data)] {
    let firstReading = """
        # 川辺の手帖

        朝の川辺を歩くと、水面に細い光が伸びていた。
        橋の下にはまだ夜の冷たさが残っている。

        ## 窓辺

        川に向いた窓を開ける。机には **青いノート** と短い鉛筆。

        > 風の音が止んでから、次の行を書く。

        - 水面の色を一行で記す。
        - 見上げた空の色をもう一行で記す。

        文字の見本：cafe\u{0301} と 🌸。
        [参照先の見本](https://example.invalid/reading)

        ## 橋を渡る

        橋の真ん中で立ち止まる。欄干の影が川の流れと重なる。

        土手の階段を上り、角の店先でひと息つく。
        開店前の看板が、通りを照らすように傾いていた。

        ## 窓辺

        帰宅して同じ窓を開けると、橋の向こうが夕焼けに染まっていた。

        桜のしおりを、閉じかけた手帖にはさんだ。

        第一原稿の末尾。
        """

    let secondReading = """
        # 丘の手帖

        丘へ続く道を歩くと、低い石垣の先に小さな庭が見えた。
        道沿いの木々には、雨上がりのしずくが残っている。

        ## 窓辺

        坂の途中の窓から、かすかにお茶の香りが届く。
        ベンチに座り、ほどけた靴ひもを結び直した。

        文字の見本：cafe\u{0301} と 🍵。

        ## 庭をめぐる

        花壇のそばでは、ひときわ低い草が風に揺れている。

        - 見つけた花の数を記す。
        - 石畳の色を記す。

        帰り道は、来た道と反対側の小さな門から出ることにした。

        ## 窓辺

        遠くの窓に明かりがともり、庭の輪郭が少しずつ夜に溶けていく。

        桜のしおりを、庭で書いたページにはさんだ。

        第二原稿の末尾。
        """

    let mixedLines = "一行目（CR）\r二行目（LF）\n三行目（CRLF）\r\n四行目（改行なし）：e\u{0301} 🍡"
    var utf16BE = Data([0xFE, 0xFF])
    for codeUnit in mixedLines.utf16 {
        utf16BE.append(UInt8(codeUnit >> 8))
        utf16BE.append(UInt8(truncatingIfNeeded: codeUnit))
    }

    // Editor benchmark only: long Japanese lines, with an identifiable final line.
    let repeatedText = String(repeating: "花びらが水面を渡り、ゆるやかな波が岸辺へ届く。", count: 28)
    let longLines = (1...192).map { "長文 \($0)：\(repeatedText)" }
    let longText = (["# 長文の折り返し試験", ""] + longLines + ["長文の終点"]).joined(separator: "\n")

    return [
        ("01-reading.md", Data((firstReading + "\n").utf8)),
        ("02-reading.md", Data((secondReading + "\n").utf8)),
        ("03-encoding.txt", utf16BE),
        ("04-long.md", Data(longText.utf8)),
    ]
}

private func makeLongManuscriptFixtures() -> [(name: String, bytes: Data)] {
    // Short paragraphs avoid hitting the editor's independent paragraph and line limits.
    let paragraph = String(repeating: "川辺の石段を降りると、春の風に桜の枝が静かに揺れていた。", count: 5) + "\n\n"
    func manuscript(bytes: Int, opening: String, closing: String) -> Data {
        let (count, padding) = (bytes - opening.utf8.count - closing.utf8.count)
            .quotientAndRemainder(dividingBy: paragraph.utf8.count)
        let source = opening + String(repeating: paragraph, count: count) + String(repeating: "x", count: padding) + closing
        return Data(source.utf8)
    }

    let formatted = manuscript(bytes: 256 * 1_024, opening: """
        # 川の校正用原稿

        | 項目 | 値 |
        | --- | --- |
        | 記号 | `&` |
        """ + "\n\n", closing: "\n\n## 校正の最後の章\n\n整形原稿の終点。")
    let first = manuscript(bytes: 10 * 1_024 * 1_024, opening: "# 第1原稿 — 川辺の長編\n\n",
                           closing: "\n\n## 終章\n\n長文の終点A")
    let second = manuscript(bytes: 10 * 1_024 * 1_024, opening: "# 第2原稿 — 川辺の長編\n\n",
                            closing: "\n\n## 終章\n\n長文の終点B")
    return [
        ("01-short.md", Data("# 次の章\n\n短い章の終点。\n".utf8)),
        ("02-format-256k.md", formatted),
        ("03-format-over-256k.md", formatted + Data([0x21])),
        ("04-manuscript-10m.md", first),
        ("05-manuscript-pair-10m.md", second),
        ("06-manuscript-over-10m.md", first + Data([0x21])),
    ]
}

private let resumeChapterDirectory = "章"

private func makeWorkspaceResumeFixtures() -> [(name: String, bytes: Data)] {
    [
        ("原稿.md", Data("# ルートの原稿\n\nルートで書いた本文。\n".utf8)),
        ("\(resumeChapterDirectory)/原稿.md", Data("# 子フォルダの原稿\n\n子フォルダで書いた本文。\n".utf8)),
        // Known encodings of the S1 sample: 日 + CRLF + # + CR.
        ("\(resumeChapterDirectory)/旧原稿-shift-jis.txt", Data([0x93, 0xFA, 0x0D, 0x0A, 0x23, 0x0D])),
        ("\(resumeChapterDirectory)/旧原稿-euc-jp.txt", Data([0xC6, 0xFC, 0x0D, 0x0A, 0x23, 0x0D])),
    ]
}

private func canonicalTemporaryDirectory() throws -> URL {
    try FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
        guard let path else { throw POSIXError(.EINVAL) }
        // On macOS, Foundation URL standardization can retain a /var alias.
        guard let resolved = realpath(path, nil) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }
}

private func generate(_ fixtures: [(name: String, bytes: Data)], subdirectories: [String]) throws -> URL {
    let temp = try canonicalTemporaryDirectory()
    let root = temp.appendingPathComponent("hazakura-acceptance-\(UUID().uuidString)", isDirectory: true)

    // This standalone process should create 0700 directories even with a stricter inherited umask.
    let oldMask = umask(0o077)
    defer { _ = umask(oldMask) }
    try createPrivateDirectory(at: root)
    var checksums = ""
    for lane in ["first", "next"] {
        let folder = root.appendingPathComponent(lane, isDirectory: true)
        try createPrivateDirectory(at: folder)
        for name in subdirectories {
            try createPrivateDirectory(at: folder.appendingPathComponent(name, isDirectory: true))
        }
        for (name, bytes) in fixtures {
            try bytes.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            checksums += "\(digest)  \(lane)/\(name)\n"
        }
    }
    // Keep the manifest outside both document directories and write it after the files.
    try Data(checksums.utf8).write(to: root.appendingPathComponent("SHA256SUMS"), options: .withoutOverwriting)
    return root
}

let fixtures: [(name: String, bytes: Data)]
let subdirectories: [String]
switch Array(CommandLine.arguments.dropFirst()) {
case []:
    fixtures = makeFixtures()
    subdirectories = []
case ["--long-manuscripts"]:
    fixtures = makeLongManuscriptFixtures()
    subdirectories = []
case ["--workspace-resume"]:
    fixtures = makeWorkspaceResumeFixtures()
    subdirectories = [resumeChapterDirectory]
default:
    FileHandle.standardError.write(Data("Usage: swift next/scripts/make-acceptance-fixtures.swift [--long-manuscripts | --workspace-resume]\n".utf8))
    exit(2)
}

do {
    print(try generate(fixtures, subdirectories: subdirectories).path)
} catch {
    FileHandle.standardError.write(Data("Could not create acceptance fixtures: \(error)\n".utf8))
    exit(1)
}
