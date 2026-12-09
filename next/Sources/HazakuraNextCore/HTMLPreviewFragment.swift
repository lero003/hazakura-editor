import Foundation
import libxml2

/// Parses manuscript markup without a base URL. Only text and presentation elements
/// are serialized. Image destinations are returned separately for the host's access checks.
package struct HTMLPreviewFragment: Sendable, Equatable {
    package static let defaultByteLimit = 512 * 1024
    package static let htmlDocumentByteLimit = 2 * 1_024 * 1_024
    package static let defaultNodeLimit = 4_096
    package static let htmlDocumentNodeLimit = 32_768
    package static let defaultMaxDepth = 48
    package static let htmlDocumentMaxDepth = 64
    package static let defaultImageLimit = 16
    package static let htmlDocumentImageLimit = 64

    package enum Part: Sendable, Equatable {
        case markup(String)
        case imageSource(URL)
    }
    package private(set) var parts: [Part] = []
    private var markup = ""
    private var remainingNodes: Int
    private let maxDepth: Int
    private let imageLimit: Int
    private var imageCount = 0

    private static let elements: Set<String> = [
        "a", "abbr", "address", "article", "aside", "b", "bdi", "bdo", "blockquote", "br", "caption",
        "center", "cite", "code", "col", "colgroup", "dd", "del", "details", "dfn", "div", "dl", "dt",
        "em", "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr",
        "i", "img", "ins", "kbd", "li", "main", "mark", "ol", "p", "pre", "q", "rp", "rt", "ruby",
        "s", "samp", "section", "small", "span", "strong", "sub", "summary", "sup", "table", "tbody",
        "td", "tfoot", "th", "thead", "time", "tr", "u", "ul", "var", "wbr"
    ]
    private static let voidElements: Set<String> = ["br", "col", "hr", "img", "wbr"]

    package init?(
        _ source: String,
        byteLimit: Int = defaultByteLimit,
        nodeLimit: Int = defaultNodeLimit,
        maxDepth: Int = defaultMaxDepth,
        imageLimit: Int = defaultImageLimit
    ) {
        guard let parser = Parser(byteLimit: byteLimit),
              parser.append(source),
              let fragment = parser.finish(nodeLimit: nodeLimit, maxDepth: maxDepth, imageLimit: imageLimit) else { return nil }
        self = fragment
    }

    /// Keep the HTML parser's open-element stack across blank lines in Markdown,
    /// so a details, list or table can contain multiple Markdown blocks.
    final class Parser {
        private let context: htmlParserCtxtPtr
        private let byteLimit: Int
        private var byteCount = 0

        init?(byteLimit: Int = HTMLPreviewFragment.defaultByteLimit) {
            guard let context = htmlCreatePushParserCtxt(nil, nil, nil, 0, nil, XML_CHAR_ENCODING_UTF8) else { return nil }
            self.context = context
            self.byteLimit = byteLimit
            let flags = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
            htmlCtxtUseOptions(context, Int32(flags))
        }

        deinit {
            xmlFreeDoc(context.pointee.myDoc)
            htmlFreeParserCtxt(context)
        }

        func append(_ markup: String) -> Bool {
            byteCount += markup.utf8.count
            guard byteCount <= byteLimit, !Task.isCancelled else { return false }
            htmlParseChunk(context, markup, Int32(markup.utf8.count), 0)
            return true
        }

        var hasOpenContainer: Bool {
            guard let name = context.pointee.name else { return false }
            return !["html", "head", "body"].contains(String(cString: name))
        }

        func finish(
            nodeLimit: Int = HTMLPreviewFragment.defaultNodeLimit,
            maxDepth: Int = HTMLPreviewFragment.defaultMaxDepth,
            imageLimit: Int = HTMLPreviewFragment.defaultImageLimit
        ) -> HTMLPreviewFragment? {
            htmlParseChunk(context, nil, 0, 1)
            guard let doc = context.pointee.myDoc else { return nil }
            return HTMLPreviewFragment(document: doc, nodeLimit: nodeLimit, maxDepth: maxDepth, imageLimit: imageLimit)
        }
    }

    private init?(document doc: xmlDocPtr, nodeLimit: Int, maxDepth: Int, imageLimit: Int) {
        self.remainingNodes = nodeLimit
        self.maxDepth = maxDepth
        self.imageLimit = imageLimit
        guard let root = xmlDocGetRootElement(doc) else { return }
        var node = root.pointee.children
        while let child = node {
            if child.pointee.type == XML_ELEMENT_NODE, String(cString: child.pointee.name) == "body" {
                guard append(child.pointee.children, depth: 0) else { return nil }
                break
            }
            node = child.pointee.next
        }
        if !markup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.markup(markup)) }
        markup = ""
    }

    private mutating func append(_ first: xmlNodePtr?, depth: Int) -> Bool {
        guard depth <= maxDepth else { return false }
        var node = first
        while let current = node {
            guard remainingNodes > 0, !Task.isCancelled else { return false }
            remainingNodes -= 1
            node = current.pointee.next
            if current.pointee.type == XML_TEXT_NODE, let content = current.pointee.content {
                markup += Self.escaped(String(cString: content))
                continue
            }
            guard current.pointee.type == XML_ELEMENT_NODE else { continue }
            let tag = String(cString: current.pointee.name)
            guard Self.elements.contains(tag) else { continue }
            markup += "<" + tag
            func attribute(_ name: String) -> String? {
                guard let attr = xmlHasProp(current, name) else { return nil }
                guard let text = attr.pointee.children else { return "" }
                guard text.pointee.type == XML_TEXT_NODE, text.pointee.next == nil,
                      let value = text.pointee.content else { return nil }
                return String(cString: value)
            }
            for key in ["alt", "title", "lang", "dir", "align", "scope"] {
                if let value = attribute(key) { markup += " " + key + "=\"" + Self.escaped(value) + "\"" }
            }
            for key in ["width", "height", "rowspan", "colspan", "start", "value"] {
                if let raw = attribute(key), let value = Int(raw), (1...4096).contains(value) {
                    markup += " \(key)=\"\(value)\""
                }
            }
            if tag == "details", attribute("open") != nil { markup += " open" }
            if tag == "img", imageCount < imageLimit, let src = attribute("src"), !src.isEmpty,
               src.utf8.count <= 4096, let url = URL(string: src) {
                parts.append(.markup(markup))
                parts.append(.imageSource(url))
                markup = ""
                imageCount += 1
            }
            markup += ">"
            if !Self.voidElements.contains(tag) {
                guard append(current.pointee.children, depth: depth + 1) else { return false }
                markup += "</" + tag + ">"
            }
        }
        return true
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
