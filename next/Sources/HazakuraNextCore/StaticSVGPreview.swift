import Foundation

/// Admit a bounded subset of local SVG for WebKit's image-only decoding context.
package enum StaticSVGPreview {
    @concurrent package static func read(from url: URL) async throws -> Data {
        let bytes = try SelectedFileBytes.readLocalFile(from: url, byteLimit: 256 * 1024)
        guard let source = String(data: bytes, encoding: .utf8), !source.contains("\0"),
              !source.contains("<!DOCTYPE"), !source.contains("<!ENTITY"), !source.contains("<?xml-stylesheet"),
              let document = try? XMLDocument(xmlString: source, options: [.nodeLoadExternalEntitiesNever]),
              let root = document.rootElement(), root.name == "svg",
              root.uri == "http://www.w3.org/2000/svg" else { throw LocalImagePreview.PreparationError.unsupportedImage }
        if let box = root.attribute(forName: "viewBox")?.stringValue {
            let fields = box.split { $0.isWhitespace || $0 == "," }
            let values = fields.compactMap { Double($0) }
            guard fields.count == 4, values.count == 4, values.allSatisfy({ $0.isFinite }),
                  values[2] > 0, values[3] > 0 else { throw LocalImagePreview.PreparationError.invalidImage }
        }
        var remaining = 1024
        guard valid(root, depth: 0, remaining: &remaining) else { throw LocalImagePreview.PreparationError.unsupportedImage }
        // Re-serialize the verified root alone. Document-level instructions are discarded.
        return Data(root.xmlString.utf8)
    }

    private static let elements: Set<String> = [
        "svg", "g", "defs", "title", "desc", "path", "rect", "circle", "ellipse", "line", "polyline",
        "polygon", "linearGradient", "radialGradient", "stop"
    ]
    private static let attributes: Set<String> = [
        "viewBox", "width", "height", "id", "role", "d", "points", "fill", "fill-rule", "stroke",
        "stroke-width", "stroke-linecap", "stroke-linejoin", "opacity", "fill-opacity", "stroke-opacity",
        "transform", "x", "y", "x1", "x2", "y1", "y2", "cx", "cy", "r", "rx", "ry", "fx", "fy",
        "gradientUnits", "gradientTransform", "offset", "stop-color", "stop-opacity"
    ]
    private static func valid(_ element: XMLElement, depth: Int, remaining: inout Int) -> Bool {
        guard remaining > 0, depth < 32, elements.contains(element.name ?? ""),
              element.uri == "http://www.w3.org/2000/svg" else { return false }
        remaining -= 1
        for attr in element.attributes ?? [] {
            guard let name = attr.name, attributes.contains(name), let value = attr.stringValue else { return false }
            if ["fill", "stroke", "stop-color"].contains(name) {
                guard value.wholeMatch(of: /(?:#[A-Fa-f0-9]{3,8}|[A-Za-z]+|url\(#[A-Za-z0-9_-]+\))/) != nil else { return false }
            }
            if name == "width" || name == "height" {
                guard let size = Double(value), size > 0, size <= 4096 else { return false }
            }
        }
        for child in element.children ?? [] {
            if let child = child as? XMLElement {
                guard valid(child, depth: depth + 1, remaining: &remaining) else { return false }
            } else if child.kind != .text && child.kind != .comment { return false }
        }
        return true
    }
}
