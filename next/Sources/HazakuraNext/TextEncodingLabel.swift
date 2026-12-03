import HazakuraNextCore

extension SelectedTextFile.Encoding {
    var displayName: String { displayName(in: .japanese) }

    func displayName(in language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .utf8: language.title("UTF-8（BOMなし）", "UTF-8 (No BOM)", "UTF-8（BOMなし）")
        case .utf8BOM: language.title("UTF-8（BOM付き）", "UTF-8 (With BOM)", "UTF-8（BOMつき）")
        case .utf16LE: language.title("UTF-16 LE（BOM付き）", "UTF-16 LE (With BOM)", "UTF-16 LE（BOMつき）")
        case .utf16BE: language.title("UTF-16 BE（BOM付き）", "UTF-16 BE (With BOM)", "UTF-16 BE（BOMつき）")
        case .legacyJapanese(.shiftJIS): "Shift-JIS"
        case .legacyJapanese(.eucJP): "EUC-JP"
        }
    }
}
