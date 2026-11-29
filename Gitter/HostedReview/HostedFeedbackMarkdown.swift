import Foundation

/// The Markdown that hosted feedback can display and edit without changing its meaning.
/// A failed conversion leaves the original source available to the caller.
enum HostedFeedbackMarkdown {
    enum Block: Equatable {
        case prose([Span])
        /// The line break before the closing fence is structural and excluded from text.
        case codeBlock(text: String, language: String?)
    }

    struct Span: Equatable {
        var text: String
        var style: Style
    }

    enum Style: Equatable {
        case plain
        case bold
        case italic
        case boldItalic
        case inlineCode
    }

    private static let blockSyntax = try! NSRegularExpression(
        pattern: #"^[ ]{0,3}(?:#[ \t#]|#$|>|(?:[-+*]|[0-9]{1,9}[.)])(?: |$)|(?:-[ ]*){3,}$|(?:\*[ ]*){3,}$|(?:_[ ]*){3,}$|(?:=+|-+)[ ]*$|/[A-Za-z_])"#)
    private static let providerSyntax = try! NSRegularExpression(
        pattern: #"(?i)(?:(?:https?|ftp)://|www\.|@[\p{L}\p{N}_-]|[#!$&][0-9]|[%~][\p{L}\p{N}_"]|\^[\p{L}\p{N}_]|\b(?:GH|GL)-[0-9]|\b[0-9a-f]{7,40}\b|:[A-Za-z0-9_+\-]+:|&(?:[a-z][a-z0-9]*|#x[0-9a-f]+|#[0-9]+);|\$[^\s$][^\n$]*\$|\$\$)"#)
    private static let colorSyntax = try! NSRegularExpression(
        pattern: #"(?i)\A(?:\\?#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})|(?:rgba?|hsla?)\([0-9.,% +/-]+\))\z"#)

    static func parse(_ source: String) -> [Block]? {
        guard source.unicodeScalars.allSatisfy({ scalar in
            scalar == "\n" || scalar == "\t" || !CharacterSet.newlines.contains(scalar)
                && scalar.properties.generalCategory != .control
        }) else { return nil }

        let lines = source.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        var blocks: [Block] = []
        while index < lines.count {
            if isBlank(lines[index]) {
                index += 1
            } else if let fence = Fence(opening: lines[index]) {
                let start = index + 1
                guard !fence.indented, validLanguage(fence.language),
                      let end = lines[start...].firstIndex(where: fence.closes) else { return nil }
                let payload = lines[start..<end]
                // One empty payload line renders a newline, which an empty model block cannot distinguish.
                guard payload.count != 1 || !payload[start].isEmpty else { return nil }
                blocks.append(.codeBlock(text: payload.joined(separator: "\n"), language: fence.language))
                index = end + 1
            } else {
                let start = index
                repeat {
                    guard isProseLine(lines[index]) else { return nil }
                    index += 1
                } while index < lines.count && !isBlank(lines[index]) && Fence(opening: lines[index]) == nil

                let paragraph = lines[start..<index]
                guard paragraph.dropLast().allSatisfy({ !$0.hasSuffix("  ") }),
                      let spans = parseProse(paragraph.joined(separator: "\n")) else { return nil }
                blocks.append(.prose(spans))
            }
        }
        return blocks
    }

    static func serialize(_ blocks: [Block]) -> String? {
        var parts: [String] = []
        var expected: [Block] = []
        for block in blocks {
            switch block {
            case .prose(let spans):
                let spans = normalizedProse(spans)
                if spans.allSatisfy({ $0.style == .plain && $0.text.utf8.allSatisfy({ $0 == 9 || $0 == 10 || $0 == 32 }) }) {
                    continue
                }
                guard let source = serializeProse(spans) else { return nil }
                parts.append(source)
                expected.append(.prose(spans))
            case .codeBlock(let text, let language):
                guard validLanguage(language) else { return nil }
                let fence = backticks(for: text, minimum: 3)
                let payload = text.isEmpty ? "" : text + "\n"
                parts.append(fence + (language ?? "") + "\n" + payload + fence)
                expected.append(block)
            }
        }
        let source = parts.joined(separator: "\n\n")
        // Delimiters and leading punctuation can acquire meaning from neighboring spans or blocks.
        guard parse(source) == expected else { return nil }
        return source
    }

    private struct Fence {
        let marker: Unicode.Scalar
        let width: Int
        let language: String?
        let indented: Bool

        init?(opening line: String) {
            let scalars = line.unicodeScalars
            let prefix = scalars.drop(while: { $0 == " " })
            let indentation = scalars.distance(from: scalars.startIndex, to: prefix.startIndex)
            guard indentation <= 3, let marker = prefix.first, marker == "`" || marker == "~" else { return nil }
            let width = prefix.prefix(while: { $0 == marker }).count
            guard width >= 3 else { return nil }
            let info = String(prefix.dropFirst(width)).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            // An opening backtick fence cannot have backticks in its info string.
            guard marker != "`" || !info.unicodeScalars.contains("`") else { return nil }
            self.marker = marker
            self.width = width
            self.language = info.isEmpty ? nil : info
            self.indented = indentation != 0
        }

        func closes(_ line: String) -> Bool {
            let scalars = line.unicodeScalars
            let prefix = scalars.drop(while: { $0 == " " })
            guard scalars.distance(from: scalars.startIndex, to: prefix.startIndex) <= 3 else { return false }
            let closingWidth = prefix.prefix(while: { $0 == marker }).count
            return closingWidth >= width && prefix.dropFirst(closingWidth).allSatisfy { $0 == " " || $0 == "\t" }
        }
    }

    private static func validLanguage(_ language: String?) -> Bool {
        guard let language else { return true }
        // Providers give some fence tags behavior beyond displaying and highlighting code.
        let specialFences: Set = [
            "suggestion", "math", "mermaid", "plantuml", "geojson", "topojson", "stl", "glql",
            "kroki", "graphviz", "dot", "ditaa", "blockdiag", "seqdiag", "actdiag", "nwdiag",
            "packetdiag", "rackdiag", "bpmn", "bytefield", "c4plantuml", "d2", "dbml",
            "erd", "excalidraw", "nomnoml", "pikchr", "structurizr", "svgbob", "umlet",
            "vega", "vegalite", "wavedrom", "wireviz"
        ]
        return language.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9_+.#-]*/#) != nil
            && !specialFences.contains(language.lowercased())
    }

    private static func isBlank(_ line: some StringProtocol) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func isProseLine(_ line: String) -> Bool {
        guard !line.utf8.starts(with: [32, 32, 32, 32]), !line.unicodeScalars.contains("\t") else { return false }
        // Headings, lists, rules, quotes, and GitLab quick actions can change the block structure or meaning.
        return !matches(blockSyntax, in: line)
    }

    private static func parseProse(_ source: String) -> [Span]? {
        let scalars = Array(source.unicodeScalars)
        var spans: [Span] = []
        var index = 0
        var plain = ""
        while index < scalars.count {
            let marker = scalars[index]
            if marker == "`" || marker == "*" || marker == "_" {
                let runEnd = endOfRun(scalars, from: index)
                if literalUnderscores(scalars, from: index, to: runEnd) {
                    plain.unicodeScalars.append(contentsOf: scalars[index..<runEnd])
                    index = runEnd
                    continue
                }
                guard !hasUnsupportedInline(plain) else { return nil }
                append(plain, style: .plain, to: &spans)
                plain = ""
                guard let span = marker == "`"
                    ? readCodeSpan(scalars, at: &index, openingEnd: runEnd)
                    : readEmphasis(scalars, at: &index, openingEnd: runEnd) else { return nil }
                append(span.text, style: span.style, to: &spans)
            } else if !readLiteral(scalars, at: &index, into: &plain) {
                return nil
            }
        }
        guard !hasUnsupportedInline(plain) else { return nil }
        append(plain, style: .plain, to: &spans)
        guard spansAlignWithCharacters(spans), !hasInlineDiff(spans) else { return nil }
        return spans
    }

    private static func spansAlignWithCharacters(_ spans: [Span]) -> Bool {
        guard spans.count > 1 else { return true }
        let text = spans.lazy.map(\.text).joined(separator: "")
        var characterBoundary = text.startIndex
        var spanBoundary = text.utf8.startIndex
        for span in spans.dropLast() {
            text.utf8.formIndex(&spanBoundary, offsetBy: span.text.utf8.count)
            while characterBoundary < spanBoundary {
                text.formIndex(after: &characterBoundary)
            }
            // The editor selects grapheme clusters. An attribute boundary may not bisect one.
            guard characterBoundary == spanBoundary else { return false }
        }
        return true
    }

    private static func readLiteral(
        _ scalars: [Unicode.Scalar], at index: inout Int, into text: inout String
    ) -> Bool {
        let scalar = scalars[index]
        if scalar == "\\", index + 1 < scalars.count {
            let next = scalars[index + 1]
            if next == "\n" { return false }
            if isASCIIPunctuation(next) {
                text.unicodeScalars.append(next)
                index += 2
                return true
            }
        }
        guard !"[]<~|".unicodeScalars.contains(scalar) else { return false }
        text.unicodeScalars.append(scalar)
        index += 1
        return true
    }

    private static func hasUnsupportedInline(_ text: String) -> Bool {
        // References and links can be supplied by either provider after CommonMark parsing.
        matches(providerSyntax, in: text)
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        !text.isEmpty && regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    private static func hasInlineDiff(_ spans: [Span]) -> Bool {
        let text = spans.lazy.map { $0.style == .inlineCode ? "\u{FFFC}" : $0.text }.joined(separator: "")
        for (opening, closing) in [("{+", "+}"), ("{-", "-}")] {
            if let start = text.range(of: opening), text[start.upperBound...].contains(closing) { return true }
        }
        return false
    }

    private static func readCodeSpan(_ scalars: [Unicode.Scalar], at index: inout Int, openingEnd: Int) -> Span? {
        let width = openingEnd - index
        var cursor = openingEnd
        while cursor < scalars.count, scalars[cursor] != "\n" {
            guard scalars[cursor] == "`" else {
                cursor += 1
                continue
            }
            let runEnd = endOfRun(scalars, from: cursor)
            if runEnd - cursor == width {
                // GitLab and GitHub also render dollar-wrapped backticks as math.
                if index > 0, scalars[index - 1] == "$", runEnd < scalars.count, scalars[runEnd] == "$" { return nil }
                var contents = scalars[openingEnd..<cursor]
                if contents.first == " ", contents.last == " ", contents.contains(where: { $0 != " " }) {
                    contents = contents.dropFirst().dropLast()
                }
                let text = String(String.UnicodeScalarView(contents))
                // GitLab can display a color swatch beside these inline code forms.
                guard !matches(colorSyntax, in: text) else { return nil }
                index = runEnd
                return Span(text: text, style: .inlineCode)
            }
            cursor = runEnd
        }
        return nil
    }

    private static func readEmphasis(_ scalars: [Unicode.Scalar], at index: inout Int, openingEnd: Int) -> Span? {
        let marker = scalars[index]
        let width = openingEnd - index
        let styles: [Style] = [.italic, .bold, .boldItalic]
        guard width <= styles.count, canUseDelimiter(scalars, from: index, to: openingEnd, opening: true) else {
            return nil
        }
        var cursor = openingEnd
        var contents = ""
        while cursor < scalars.count {
            let next = scalars[cursor]
            if next == "*" || next == "_" {
                let runEnd = endOfRun(scalars, from: cursor)
                if literalUnderscores(scalars, from: cursor, to: runEnd) {
                    contents.unicodeScalars.append(contentsOf: scalars[cursor..<runEnd])
                    cursor = runEnd
                    continue
                }
                guard next == marker, runEnd - cursor == width,
                      canUseDelimiter(scalars, from: cursor, to: runEnd, opening: false),
                      !hasUnsupportedInline(contents) else { return nil }
                index = runEnd
                return Span(text: contents, style: styles[width - 1])
            }
            guard next != "`", readLiteral(scalars, at: &cursor, into: &contents) else { return nil }
        }
        return nil
    }

    private static func endOfRun(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        let marker = scalars[start]
        return scalars[start...].firstIndex(where: { $0 != marker }) ?? scalars.endIndex
    }

    private static func literalUnderscores(_ scalars: [Unicode.Scalar], from start: Int, to end: Int) -> Bool {
        guard scalars[start] == "_", start > 0, end < scalars.count else { return false }
        return [scalars[start - 1], scalars[end]].allSatisfy {
            !$0.properties.isWhitespace && !isPunctuation($0)
        }
    }

    private static func canUseDelimiter(
        _ scalars: [Unicode.Scalar], from start: Int, to end: Int, opening: Bool
    ) -> Bool {
        let before = start == 0 ? " " : scalars[start - 1]
        let after = end == scalars.count ? " " : scalars[end]
        return canUseDelimiter(scalars[start], before: before, after: after, opening: opening)
    }

    private static func canUseDelimiter(
        _ marker: Unicode.Scalar, before: Unicode.Scalar, after: Unicode.Scalar, opening: Bool
    ) -> Bool {
        let left = !after.properties.isWhitespace
            && (!isPunctuation(after) || before.properties.isWhitespace || isPunctuation(before))
        let right = !before.properties.isWhitespace
            && (!isPunctuation(before) || after.properties.isWhitespace || isPunctuation(after))
        if marker == "*" { return opening ? left : right }
        return opening ? left && (!right || isPunctuation(before)) : right && (!left || isPunctuation(after))
    }

    private static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        isASCIIPunctuation(scalar) || CharacterSet.punctuationCharacters.contains(scalar)
    }

    private static func isASCIIPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 33...47, 58...64, 91...96, 123...126: true
        default: false
        }
    }

    private static func normalizedProse(_ spans: [Span]) -> [Span] {
        var normalized: [Span] = []
        for span in spans {
            switch span.style {
            case .plain, .inlineCode:
                append(span.text, style: span.style, to: &normalized)
            case .bold, .italic, .boldItalic:
                // Markdown emphasis needs non-whitespace immediately inside the delimiters.
                let scalars = span.text.unicodeScalars
                let leading = scalars.prefix(while: \.properties.isWhitespace)
                let remainder = scalars.dropFirst(leading.count)
                let trailingCount = remainder.reversed().prefix(while: \.properties.isWhitespace).count
                append(String(leading), style: .plain, to: &normalized)
                append(String(remainder.dropLast(trailingCount)), style: span.style, to: &normalized)
                append(String(remainder.suffix(trailingCount)), style: .plain, to: &normalized)
            }
        }
        return normalized
    }

    private static func append(_ text: String, style: Style, to spans: inout [Span]) {
        guard !text.isEmpty else { return }
        if style != .inlineCode, spans.last?.style == style {
            spans[spans.count - 1].text += text
        } else {
            spans.append(Span(text: text, style: style))
        }
    }

    private static func serializeProse(_ spans: [Span]) -> String? {
        var source = ""
        var index = spans.startIndex
        while index < spans.endIndex {
            let emphasis = spans[index...].prefix { emphasisWidth($0.style) > 0 }
            if emphasis.isEmpty {
                guard let markup = serialize(spans[index]) else { return nil }
                source += markup
                index += 1
            } else {
                // Adjacent emphasis runs need different delimiters. Use asterisks last when an underscore
                // would be intraword at the right edge.
                let next = spans.dropFirst(emphasis.endIndex).first
                let startsWithUnderscore = emphasis.count.isMultiple(of: 2) && next?.style == .plain
                    && !canUseDelimiter("_", before: emphasis.last?.text.unicodeScalars.last ?? " ",
                                        after: next?.text.unicodeScalars.first ?? " ", opening: false)
                for (offset, span) in emphasis.enumerated() {
                    let marker: Character = offset.isMultiple(of: 2) == startsWithUnderscore ? "_" : "*"
                    guard let markup = serialize(span, emphasisMarker: marker) else { return nil }
                    source += markup
                }
                index = emphasis.endIndex
            }
        }
        return source.components(separatedBy: "\n").map(escapeLiteralBlockMarker).joined(separator: "\n")
    }

    private static func escapeLiteralBlockMarker(_ line: String) -> String {
        guard !isProseLine(line),
              let match = line.firstMatch(of: #/^[ ]{0,3}(?:[0-9]{1,9})?([#+=.)-])/#.matchingSemantics(.unicodeScalar))
        else { return line }
        var escaped = line
        escaped.insert("\\", at: match.1.startIndex)
        return escaped
    }

    private static func emphasisWidth(_ style: Style) -> Int {
        switch style {
        case .plain, .inlineCode: 0
        case .italic: 1
        case .bold: 2
        case .boldItalic: 3
        }
    }

    private static func serialize(_ span: Span, emphasisMarker: Character = "*") -> String? {
        if span.style == .inlineCode {
            guard !span.text.unicodeScalars.contains("\n") else { return nil }
            let fence = backticks(for: span.text, minimum: 1)
            let edges = [span.text.unicodeScalars.first, span.text.unicodeScalars.last]
            let needsPadding = edges.contains(" ") || edges.contains("`")
            let isAllSpaces = span.text.unicodeScalars.allSatisfy { $0 == " " }
            let padding = needsPadding && !isAllSpaces ? " " : ""
            return fence + padding + span.text + padding + fence
        }
        let marker = String(repeating: emphasisMarker, count: emphasisWidth(span.style))
        var literal = ""
        for scalar in span.text.unicodeScalars {
            if "\\`*_[]<>~|".unicodeScalars.contains(scalar) { literal.append("\\") }
            literal.unicodeScalars.append(scalar)
        }
        return marker + literal + marker
    }

    private static func backticks(for text: String, minimum: Int) -> String {
        var length = minimum
        var run = 0
        for byte in text.utf8 {
            run = byte == 96 ? run + 1 : 0
            length = max(length, run + 1)
        }
        return String(repeating: "`", count: length)
    }
}
