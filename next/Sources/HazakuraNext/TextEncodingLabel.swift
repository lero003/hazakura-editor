import HazakuraNextCore

extension SelectedTextFile.Encoding {
    var displayName: String {
        switch self {
        case .utf8: "UTF-8（BOMなし）"
        case .utf8BOM: "UTF-8（BOM付き）"
        case .utf16LE: "UTF-16 LE（BOM付き）"
        case .utf16BE: "UTF-16 BE（BOM付き）"
        case .legacyJapanese(.shiftJIS): "Shift-JIS"
        case .legacyJapanese(.eucJP): "EUC-JP"
        }
    }
}
