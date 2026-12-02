import Foundation

/// Builds source text only. The caller must independently validate the selected image with `LocalImagePreview.read`.
package enum LocalMarkdownImageReference {
    package enum ReferenceError: Error, Equatable {
        case invalidSelection, notSameDirectory, unsupportedManuscript, unsupportedImage
    }

    package static func make(image: URL, manuscript: URL) throws -> String {
        let imagePath = try filePath(image)
        let manuscriptPath = try filePath(manuscript)
        guard imagePath.parent.elementsEqual(manuscriptPath.parent) else {
            throw ReferenceError.notSameDirectory
        }
        switch fileExtension(manuscriptPath.leaf) {
        case "md", "markdown": break
        default: throw ReferenceError.unsupportedManuscript
        }
        switch fileExtension(imagePath.leaf) {
        case "png", "jpg", "jpeg": break
        default: throw ReferenceError.unsupportedImage
        }

        let hex = Array("0123456789ABCDEF".utf8)
        var reference = Array("![](./".utf8)
        for byte in imagePath.leaf {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E: // RFC 3986 unreserved
                reference.append(byte)
            default:
                reference.append(0x25) // %
                reference.append(hex[Int(byte >> 4)])
                reference.append(hex[Int(byte & 0x0F)])
            }
        }
        reference.append(0x29) // )
        return String(decoding: reference, as: UTF8.self)
    }

    private typealias PathBytes = String.UTF8View.SubSequence

    private static func filePath(_ url: URL) throws -> (parent: PathBytes, leaf: PathBytes) {
        let slash: UInt8 = 0x2F
        guard SelectedFileURL.isLocalAbsolute(url),
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              raw.utf8.first == slash,
              let decoded = raw.removingPercentEncoding else { throw ReferenceError.invalidSelection }

        // Work on path bytes, not Characters or standardized URLs. Percent decoding may
        // expose a delimiter or dot segment, and even a slash can be part of a grapheme cluster.
        let path = decoded.utf8
        let segments = path.split(separator: slash, omittingEmptySubsequences: false)
        guard segments.count == raw.utf8.split(separator: slash, omittingEmptySubsequences: false).count,
              let lastSlash = path.lastIndex(of: slash), let leaf = segments.last,
              !path.contains(0),
              segments.dropFirst().allSatisfy({
                  !$0.isEmpty && !$0.elementsEqual([0x2E]) && !$0.elementsEqual([0x2E, 0x2E])
              }) else { throw ReferenceError.invalidSelection }
        return (path[..<lastSlash], leaf)
    }

    private static func fileExtension(_ name: PathBytes) -> String? {
        guard let dot = name.lastIndex(of: 0x2E), dot != name.startIndex else { return nil }
        let suffix = name[name.index(after: dot)...]
        guard suffix.allSatisfy({ $0 < 0x80 }) else { return nil }
        return String(decoding: suffix, as: UTF8.self).lowercased()
    }
}
