import BackgroundAssets
import CoreFoundation
import ExtensionFoundation
import Foundation
import StoreKit

@main
struct DownloaderExtension: StoreDownloaderExtension {
    func shouldDownload(_ assetPack: AssetPack) -> Bool {
        guard assetPack.id.utf8.elementsEqual("hazakura-coreai-gemma4-e4b-v2".utf8),
              let expectedVersion = Self.expectedVersion(Bundle.main.infoDictionary?["HazakuraCoreAIManagedPackVersion"])
        else { return false }
        // This only filters candidates. The distribution manifest sets the download policy.
        return assetPack.version == expectedVersion
    }

    private static func expectedVersion(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              ["c", "C", "s", "S", "i", "I", "l", "L", "q", "Q"].contains(String(cString: number.objCType)),
              let version = Int(number.stringValue), version > 0 else { return nil }
        return version
    }
}
