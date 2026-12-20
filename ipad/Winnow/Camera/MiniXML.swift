import Foundation

/// A small XML tree, enough for the camera's answers: element names without their prefix, attributes, text, children.
/// The camera's documents are a few kilobytes, so building the whole tree is fine.
final class XMLNode {
    let name: String
    let attributes: [String: String]
    var text = ""
    var children: [XMLNode] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    /// The first child with this name.
    func child(_ name: String) -> XMLNode? { children.first { $0.name == name } }

    /// Every descendant with this name, in document order.
    func all(_ name: String) -> [XMLNode] {
        var found: [XMLNode] = []
        for c in children {
            if c.name == name { found.append(c) }
            found += c.all(name)
        }
        return found
    }

    /// The first descendant with this name.
    func first(_ name: String) -> XMLNode? {
        for c in children {
            if c.name == name { return c }
            if let hit = c.first(name) { return hit }
        }
        return nil
    }

    /// An attribute by its name without prefix (`size`, or `dlna:profileID` read as `profileID`).
    func attr(_ name: String) -> String? {
        if let v = attributes[name] { return v }
        return attributes.first { $0.key.split(separator: ":").last.map(String.init) == name }?.value
    }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func parse(_ data: Data) -> XMLNode? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        guard parser.parse() else { return nil }
        return builder.root
    }

    static func parse(_ string: String) -> XMLNode? { parse(Data(string.utf8)) }

    private final class Builder: NSObject, XMLParserDelegate {
        let root = XMLNode(name: "#document", attributes: [:])
        private var stack: [XMLNode] = []

        override init() { super.init(); stack = [root] }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            let node = XMLNode(name: local, attributes: attributes)
            stack.last?.children.append(node)
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if stack.count > 1 { stack.removeLast() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
        }
    }
}
