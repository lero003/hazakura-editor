import Foundation

/// Lexical image references only. Matching a name does not validate or authorize an image read.
package enum LocalMarkdownImageReference {
    package enum ReferenceError: Error, Equatable {
        case invalidSelection, notSameDirectory, unsupportedManuscript, unsupportedImage
    }

    package struct Leaf: Sendable, Hashable {
        // ASCII encoding gives byte-exact identity without String's Unicode canonical equivalence.
        fileprivate let percentEncodedName: String

        fileprivate init(percentEncodedName: String) {
            self.percentEncodedName = percentEncodedName
        }
    }

    package static func make(image: URL, manuscript: URL) throws -> String {
        try insertion(image: image, manuscript: manuscript).source
    }

    package static func insertion(image: URL, manuscript: URL) throws -> (source: String, leaf: Leaf) {
        let name = try selectedImageName(image: image, manuscript: manuscript)
        return ("![](./\(name))", Leaf(percentEncodedName: name))
    }

    package static func parse(_ destination: URL) -> Leaf? {
        guard destination.baseURL == nil,
              let components = URLComponents(url: destination, resolvingAgainstBaseURL: false),
              components.scheme == nil, components.percentEncodedHost == nil,
              components.percentEncodedQuery == nil, components.percentEncodedFragment == nil else { return nil }

        // Strip at most one literal "./" and decode once. A percent-encoded slash or
        // NUL is ineligible; a filename containing a literal "%2F" or "%00" is not.
        let path = components.percentEncodedPath.utf8
        let rawLeaf = path.starts(with: "./".utf8) ? path.dropFirst(2) : path[...]
        guard let decoded = String(decoding: rawLeaf, as: UTF8.self).removingPercentEncoding,
              !decoded.utf8.contains(where: { $0 == 0x2F || $0 == 0 }),
              isSupportedImage(decoded.utf8[...]) else { return nil }
        return Leaf(percentEncodedName: encode(decoded.utf8[...]))
    }

    package static func matches(_ leaf: Leaf, image: URL, manuscript: URL) throws -> Bool {
        try selectedImageName(image: image, manuscript: manuscript) == leaf.percentEncodedName
    }

    private typealias PathBytes = String.UTF8View.SubSequence

    private static func selectedImageName(image: URL, manuscript: URL) throws -> String {
        let imagePath = try filePath(image)
        let manuscriptPath = try filePath(manuscript)
        guard imagePath.parent.elementsEqual(manuscriptPath.parent) else {
            throw ReferenceError.notSameDirectory
        }
        switch fileExtension(manuscriptPath.leaf) {
        case "md", "markdown": break
        default: throw ReferenceError.unsupportedManuscript
        }
        guard isSupportedImage(imagePath.leaf) else { throw ReferenceError.unsupportedImage }
        return encode(imagePath.leaf)
    }

    private static func isSupportedImage(_ name: PathBytes) -> Bool {
        switch fileExtension(name) {
        case "png", "jpg", "jpeg": true
        default: false
        }
    }

    private static func encode(_ name: PathBytes) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var encoded: [UInt8] = []
        for byte in name {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E: // RFC 3986 unreserved
                encoded.append(byte)
            default:
                encoded.append(0x25) // %
                encoded.append(hex[Int(byte >> 4)])
                encoded.append(hex[Int(byte & 0x0F)])
            }
        }
        return String(decoding: encoded, as: UTF8.self)
    }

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
