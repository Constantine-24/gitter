import Foundation

/// The Markdown that hosted feedback can display and edit without changing its meaning.
/// A failed conversion leaves the original source available to the caller.
enum HostedFeedbackMarkdown {
    enum Block: Equatable {
        case prose([Span])
        case heading(level: Int, spans: [Span])
        case list(orderedStart: Int?, items: [[Span]])
        indirect case quote([Block])
        /// The line break before the closing fence is structural and excluded from text.
        case codeBlock(text: String, language: String?)
    }

    struct Span: Equatable {
        var text: String
        var style: Style
        var link: String? = nil

        static func == (lhs: Span, rhs: Span) -> Bool {
            lhs.text == rhs.text && lhs.style == rhs.style && sameLink(lhs.link, rhs.link)
        }
    }

    enum Style: Equatable {
        case plain
        case bold
        case italic
        case boldItalic
        case inlineCode
    }

    private static let blockSyntax = try! NSRegularExpression(
        pattern: #"^[ ]{0,3}(?:#{1,6}(?:[ \t]|$)|>|(?:[-+*]|[0-9]{1,9}[.)])(?:[ \t]|$)|(?:=+|-+)[ ]*$|/[A-Za-z_])"#)
    private static let ruleSyntax = try! NSRegularExpression(
        pattern: #"^[ ]{0,3}(?:(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})$"#)
    private static let providerReferences = try! NSRegularExpression(
        pattern: #"(?i)(?:(?:https?|ftp)://|www\.|@[\p{L}\p{N}_-]|[!$&][0-9]|(?<=[\p{L}\p{M}\p{N}_./-])#[0-9]|[%~][\p{L}\p{N}_"]|\^[\p{L}\p{N}_]|\b(?:GH|GL)-[0-9]|\b[0-9a-f]{7,40}\b|:[A-Za-z0-9_+\-]+:)"#)
    private static let providerMarkup = try! NSRegularExpression(
        pattern: #"(?i)&(?:[a-z][a-z0-9]*|#x[0-9a-f]+|#[0-9]+);|\$[^\s$][^\n$]*\$|\$\$"#)
    private static let colorSyntax = try! NSRegularExpression(
        pattern: #"(?i)\A(?:\\?#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})|(?:rgba?|hsla?)\([0-9.,% +/-]+\))\z"#)
    private static let linkEscapeSyntax = try! NSRegularExpression(
        pattern: #"%(?![a-fA-F0-9]{2})|&(?:[a-zA-Z][a-zA-Z0-9]*|#[xX][0-9a-fA-F]+|#[0-9]+);"#)
    private static let maximumQuoteDepth = 8

    static func linkDestination(_ target: String) -> URL? {
        // Markdown entity decoding and automatic URL repair can otherwise change the destination.
        let invalidCharacters = "<>\"\\`{}|^".unicodeScalars
        guard target.unicodeScalars.allSatisfy({ scalar in
            !scalar.properties.isWhitespace && scalar.properties.generalCategory != .control
                && scalar.properties.generalCategory != .format
                && !invalidCharacters.contains(scalar)
        }), !matches(linkEscapeSyntax, in: target),
              let url = URL(string: target), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil
        else { return nil }
        let prefix = scheme + "://"
        guard target.prefix(prefix.count).lowercased() == prefix,
              !target.dropFirst(prefix.count).prefix(while: { !"/?#".contains($0) }).contains("%")
        else { return nil }
        return url
    }

    static func parse(_ source: String) -> [Block]? {
        guard source.unicodeScalars.allSatisfy({ scalar in
            scalar == "\n" || scalar == "\t" || !CharacterSet.newlines.contains(scalar)
                && scalar.properties.generalCategory != .control
        }) else { return nil }

        return parseBlocks(lines(in: source), quoteDepth: 0, forDiscussion: false)
    }

    /// Published notes may display supported blocks alongside provider-specific source.
    static func discussionBlocks(_ source: String) -> [Block] {
        if let blocks = parse(source) { return blocks }
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return parseBlocks(lines(in: normalized), quoteDepth: 0, forDiscussion: true) ?? [.prose(literal(source))]
    }

    private static func lines(in source: String) -> [String] {
        source.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func literal(_ source: String) -> [Span] {
        [.init(text: source, style: .plain)]
    }

    private static func parseBlocks(_ lines: [String], quoteDepth: Int, forDiscussion: Bool) -> [Block]? {
        var index = 0
        var blocks: [Block] = []
        while index < lines.count {
            if isBlank(lines[index]) {
                index += 1
                continue
            }
            let start = index
            if let block = parseBlock(lines, at: &index, quoteDepth: quoteDepth, forDiscussion: forDiscussion) {
                blocks.append(block)
            } else if forDiscussion {
                blocks.append(.prose(literal(lines[start..<index].joined(separator: "\n"))))
            } else {
                return nil
            }
        }
        return blocks
    }

    // Consume a whole candidate block, including unsupported fenced content, before falling back to literal text.
    private static func parseBlock(
        _ lines: [String], at index: inout Int, quoteDepth: Int, forDiscussion: Bool
    ) -> Block? {
        let line = lines[index]
        if let fence = Fence(opening: line) {
            let start = index + 1
            let end = lines[start...].firstIndex(where: fence.closes)
            index = end.map { $0 + 1 } ?? lines.count
            guard !fence.indented, validLanguage(fence.language), let end else { return nil }
            let payload = lines[start..<end]
            // One empty payload line renders a newline, which an empty model block cannot distinguish.
            guard payload.count != 1 || !payload[start].isEmpty else { return nil }
            return .codeBlock(text: payload.joined(separator: "\n"), language: fence.language)
        }
        if forDiscussion {
            if let end = opaqueHTMLEnd(in: lines, at: index) {
                index = end
                return nil
            }
            if matches(ruleSyntax, in: line) {
                index += 1
                return nil
            }
        }
        if let heading = headingParts(line) {
            index += 1
            guard !heading.text.unicodeScalars.contains("\t"),
                  let spans = parseProse(heading.text, forDiscussion: forDiscussion) else { return nil }
            return .heading(level: heading.level, spans: spans)
        }
        if quoteContent(line) != nil {
            var quoted: [String] = []
            while index < lines.count, let content = quoteContent(lines[index]) {
                quoted.append(content)
                index += 1
            }
            // Without an explicit marker this could be a lazy continuation of the quote.
            guard quoteDepth < maximumQuoteDepth, index == lines.count || isBlank(lines[index]),
                  let nested = parseBlocks(quoted, quoteDepth: quoteDepth + 1, forDiscussion: forDiscussion) else { return nil }
            return .quote(nested)
        }
        if let item = ListItem(line) {
            return parseList(lines, at: &index, first: item, forDiscussion: forDiscussion).map {
                .list(orderedStart: item.ordinal, items: $0)
            }
        }

        let start = index
        repeat { index += 1 } while index < lines.count && !endsProse(lines[index], forDiscussion: forDiscussion)
        let paragraph = lines[start..<index]
        guard paragraph.allSatisfy(isProseLine), paragraph.dropLast().allSatisfy({ !$0.hasSuffix("  ") }),
              let spans = parseProse(paragraph.joined(separator: "\n"), forDiscussion: forDiscussion) else { return nil }
        return .prose(spans)
    }

    static func serialize(_ blocks: [Block]) -> String? {
        guard let (source, expected) = serializeBlocks(blocks, quoteDepth: 0),
              parse(source) == expected else { return nil }
        return source
    }

    /// Recover the current structure for an explicit switch to source editing.
    /// Rich Text publication uses serialize, which also verifies the round trip.
    static func draftSource(_ blocks: [Block]) -> String? {
        serializeBlocks(blocks, quoteDepth: 0)?.source
    }

    private static func serializeBlocks(
        _ blocks: [Block], quoteDepth: Int
    ) -> (source: String, expected: [Block])? {
        var parts: [String] = []
        var expected: [Block] = []
        for block in blocks {
            switch block {
            case .prose(let spans):
                let spans = normalizedProse(spans)
                if spans.allSatisfy({ $0.link == nil && $0.style == .plain
                    && $0.text.utf8.allSatisfy({ $0 == 9 || $0 == 10 || $0 == 32 }) }) {
                    continue
                }
                guard let source = serializeProse(spans) else { return nil }
                parts.append(source)
                expected.append(.prose(spans))
            case .heading(let level, let spans):
                let spans = normalizedHeading(spans)
                guard (1...6).contains(level), var text = serializeProse(spans),
                      !text.unicodeScalars.contains("\n") else { return nil }
                if let closing = headingClosingMarker(text) {
                    text.insert("\\", at: closing.lowerBound)
                }
                parts.append(String(repeating: "#", count: level) + " " + text)
                expected.append(.heading(level: level, spans: spans))
            case .list(let orderedStart, let items):
                guard !items.isEmpty, (0...999_999_999).contains(orderedStart ?? 0) else { return nil }
                let normalized = items.map(normalizedProse)
                var lines: [String] = []
                for (index, spans) in normalized.enumerated() {
                    guard let text = serializeProse(spans),
                          !text.unicodeScalars.contains("\n") else { return nil }
                    let marker = orderedStart.map { start in
                        // CommonMark only uses the first number and caps each marker at nine digits.
                        "\(index <= 999_999_999 - start ? start + index : 1)."
                    } ?? "-"
                    lines.append(text.isEmpty ? marker : marker + " " + text)
                }
                parts.append(lines.joined(separator: "\n"))
                expected.append(.list(orderedStart: orderedStart, items: normalized))
            case .quote(let blocks):
                guard quoteDepth < maximumQuoteDepth,
                      let (text, normalized) = serializeBlocks(blocks, quoteDepth: quoteDepth + 1) else { return nil }
                let lines = text.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
                parts.append(lines.joined(separator: "\n"))
                expected.append(.quote(normalized))
            case .codeBlock(let text, let language):
                guard validLanguage(language) else { return nil }
                let fence = backticks(for: text, minimum: 3)
                let payload = text.isEmpty ? "" : text + "\n"
                parts.append(fence + (language ?? "") + "\n" + payload + fence)
                expected.append(block)
            }
        }
        // Delimiters and leading punctuation can acquire meaning from neighboring spans or blocks.
        return (parts.joined(separator: "\n\n"), expected)
    }

    private static let headingWhitespace = CharacterSet(charactersIn: " \t")

    private static func headingParts(_ line: String) -> (level: Int, text: String)? {
        guard let match = line.firstMatch(of: #/^[ ]{0,3}(#{1,6})[ \t]+(.*)$/#.matchingSemantics(.unicodeScalar))
        else { return nil }
        var text = match.2.trimmingCharacters(in: headingWhitespace)
        if let closing = headingClosingMarker(text) {
            text = text[..<closing.lowerBound].trimmingCharacters(in: headingWhitespace)
        }
        return (match.1.count, text)
    }

    private static func headingClosingMarker(_ text: String) -> Range<String.Index>? {
        guard let hashes = text.firstMatch(of: #/(?:^|[ \t]+)(#+)$/#.matchingSemantics(.unicodeScalar))?.1
        else { return nil }
        return hashes.startIndex..<hashes.endIndex
    }

    private static func quoteContent(_ line: String) -> String? {
        guard let marker = line.firstMatch(of: #/^[ ]{0,3}> ?/#.matchingSemantics(.unicodeScalar)) else { return nil }
        return String(line[marker.range.upperBound...])
    }

    private struct ListItem {
        let marker: Character
        let ordinal: Int?
        let indentation: Int
        let contentIndentation: Int
        let text: String
        var isOrdered: Bool { ordinal != nil }

        func containsContinuation(_ line: String) -> Bool {
            line.utf8.prefix(while: { $0 == 32 }).count >= contentIndentation
        }

        init?(_ line: String) {
            guard !matches(ruleSyntax, in: line),
                  let match = line.wholeMatch(of: #/([ ]{0,3})([-+*]|([0-9]{1,9})[.)])(?:([ ]+)(.*))?/#.matchingSemantics(.unicodeScalar)),
                  let marker = match.2.last else { return nil }
            let text = String(match.5 ?? "")
            let padding = match.4?.count ?? 0
            guard text.isEmpty || padding <= 4 else { return nil }
            self.marker = marker
            self.ordinal = match.3.flatMap { Int($0) }
            self.indentation = match.1.count
            self.contentIndentation = match.1.count + match.2.count + max(padding, 1)
            self.text = text
        }
    }

    private static func parseList(
        _ lines: [String], at index: inout Int, first: ListItem, forDiscussion: Bool
    ) -> [[Span]]? {
        var owner = first
        func unsupported() -> [[Span]]? {
            if forDiscussion { consumeUnsupportedList(lines, at: &index, owner: owner) }
            return nil
        }
        var items: [[Span]] = []
        while index < lines.count, let item = ListItem(lines[index]),
              item.marker == first.marker, item.indentation == first.indentation {
            owner = item
            index += 1
            guard Fence(opening: item.text) == nil, isProseLine(item.text) else { return unsupported() }
            var text = item.text
            if forDiscussion {
                while index < lines.count, !isBlank(lines[index]), item.containsContinuation(lines[index]) {
                    let continuation = String(lines[index].unicodeScalars.dropFirst(item.contentIndentation))
                    guard Fence(opening: continuation) == nil, isProseLine(continuation) else { return unsupported() }
                    text += "\n" + continuation
                    index += 1
                }
            }
            guard let spans = parseProse(text, forDiscussion: forDiscussion) else { return unsupported() }
            items.append(spans)
        }
        // Check for remaining continuation lines and loose items that the flat model cannot represent.
        guard let nextIndex = lines[index...].firstIndex(where: { !isBlank($0) }) else { return items }
        let next = lines[nextIndex]
        let indent = next.utf8.prefix(while: { $0 == 32 }).count
        guard indent <= first.indentation, next.utf8.dropFirst(indent).first != 9 else { return unsupported() }
        if let nextItem = ListItem(next) {
            // An adjacent list of the same kind would merge when we write canonical markers.
            guard forDiscussion || nextItem.isOrdered != first.isOrdered else { return unsupported() }
        } else {
            guard nextIndex > index || (forDiscussion && endsProse(next, forDiscussion: true)) else { return unsupported() }
        }
        return items
    }

    private static func consumeUnsupportedList(_ lines: [String], at index: inout Int, owner: ListItem) {
        // Keep indented content inside the literal list, including fences and HTML that span blank lines.
        var owner = owner
        while index < lines.count {
            if isBlank(lines[index]) {
                guard let next = lines[index...].firstIndex(where: { !isBlank($0) }),
                      owner.containsContinuation(lines[next]) else { return }
                index = next
            }
            let line = lines[index]
            if let item = ListItem(line) {
                if item.indentation == owner.indentation { owner = item }
            } else if !owner.containsContinuation(line), endsProse(line, forDiscussion: true) {
                return
            }
            index += 1
        }
    }

    private static func endsProse(_ line: String, forDiscussion: Bool) -> Bool {
        if isBlank(line) || Fence(opening: line) != nil || headingParts(line) != nil || quoteContent(line) != nil {
            return true
        }
        if forDiscussion, matches(ruleSyntax, in: line) || htmlTermination(in: line) != nil { return true }
        guard let item = ListItem(line), !item.text.isEmpty else { return false }
        return item.ordinal == nil || item.ordinal == 1
    }

    private static func opaqueHTMLEnd(in lines: [String], at index: Int) -> Int? {
        switch htmlTermination(in: lines[index], allowsStandaloneTag: true) {
        case .blankLine:
            return lines[(index + 1)...].firstIndex(where: isBlank) ?? lines.count
        case .delimiter(let suffix, let closer):
            if suffix.range(of: closer, options: .caseInsensitive) != nil { return index + 1 }
            return lines[(index + 1)...].firstIndex { $0.range(of: closer, options: .caseInsensitive) != nil }
                .map { $0 + 1 } ?? lines.count
        case nil:
            return nil
        }
    }

    private enum HTMLTermination {
        case blankLine
        case delimiter(suffix: String, closer: String)
    }

    // CommonMark block tags end at a blank line. Inline tags stay in the surrounding paragraph.
    private static let htmlBlockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col",
        "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer",
        "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe",
        "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p",
        "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul"
    ]

    private static let standaloneHTMLTag = try! NSRegularExpression(
        pattern: #"""
        \A\x20{0,3}<
        (?: /[A-Za-z][A-Za-z0-9-]*[\x20\t]*
          | [A-Za-z][A-Za-z0-9-]*
            (?: [\x20\t]+[A-Za-z_:][A-Za-z0-9_.:-]*
                (?: [\x20\t]*=[\x20\t]*(?: "[^"]*" | '[^']*' | [^\x20\t"'=<>`]+ ) )?
            )*[\x20\t]*/?
        )>[\x20\t]*\z
        """#, options: .allowCommentsAndWhitespace)

    private static func htmlTermination(in line: String, allowsStandaloneTag: Bool = false) -> HTMLTermination? {
        guard line.unicodeScalars.contains("<") else { return nil }
        // CommonMark's raw-text HTML blocks keep their contents opaque across blank lines.
        if let tag = line.firstMatch(of: #/^[ ]{0,3}<(pre|script|style|textarea)(?=[ \t>]|$)/#.ignoresCase()) {
            return .delimiter(suffix: String(line[tag.range.upperBound...]), closer: "</\(tag.1)>")
        }
        if let tag = line.firstMatch(of: #/^[ ]{0,3}<\/?([A-Za-z][A-Za-z0-9-]*)(?=[ \t>]|\/>|$)/#),
           htmlBlockTags.contains(tag.1.lowercased()) {
            return .blankLine
        }
        // A complete standalone tag may start a block, but it cannot interrupt a paragraph.
        if allowsStandaloneTag, matches(standaloneHTMLTag, in: line) { return .blankLine }
        guard line.contains("<!--") else { return nil }
        let scalars = Array(line.unicodeScalars)
        var index = 0
        while index < scalars.count {
            if scalars[index] == "\\", index + 1 < scalars.count, isASCIIPunctuation(scalars[index + 1]) {
                index += 2
            } else if scalars[index] == "`" {
                let openingEnd = endOfRun(scalars, from: index)
                index = closingCodeDelimiter(scalars, openingEnd: openingEnd, width: openingEnd - index)?.upperBound
                    ?? openingEnd
            } else if scalars[index] == "<", scalars[index...].starts(with: "<!--".unicodeScalars) {
                return .delimiter(suffix: String(String.UnicodeScalarView(scalars[(index + 4)...])), closer: "-->")
            } else {
                index += 1
            }
        }
        return nil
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
        return !matches(blockSyntax, in: line) && !matches(ruleSyntax, in: line)
    }

    private static func parseProse(_ source: String, allowsLinks: Bool = true, forDiscussion: Bool) -> [Span]? {
        let scalars = Array(source.unicodeScalars)
        var spans: [Span] = []
        var index = 0
        var plain = ""
        while index < scalars.count {
            let marker = scalars[index]
            if marker == "[" {
                guard allowsLinks, !hasUnsupportedInline(plain, forDiscussion: forDiscussion),
                      let label = readLink(scalars, at: &index, forDiscussion: forDiscussion) else { return nil }
                append(plain, style: .plain, to: &spans)
                plain = ""
                // Adjacent links to the same target cannot retain separate activation ranges.
                guard !sameLink(spans.last?.link, label.first?.link) else { return nil }
                spans.append(contentsOf: label)
            } else if marker == "!", index + 1 < scalars.count, scalars[index + 1] == "[" {
                return nil
            } else if marker == "`" || marker == "*" || marker == "_" {
                let runEnd = endOfRun(scalars, from: index)
                if literalUnderscores(scalars, from: index, to: runEnd) {
                    plain.unicodeScalars.append(contentsOf: scalars[index..<runEnd])
                    index = runEnd
                    continue
                }
                guard !hasUnsupportedInline(plain, forDiscussion: forDiscussion) else { return nil }
                append(plain, style: .plain, to: &spans)
                plain = ""
                guard let span = marker == "`"
                    ? readCodeSpan(scalars, at: &index, openingEnd: runEnd)
                    : readEmphasis(scalars, at: &index, openingEnd: runEnd, forDiscussion: forDiscussion) else { return nil }
                append(span.text, style: span.style, to: &spans)
            } else if !readLiteral(scalars, at: &index, into: &plain) {
                return nil
            }
        }
        guard !hasUnsupportedInline(plain, forDiscussion: forDiscussion) else { return nil }
        append(plain, style: .plain, to: &spans)
        guard spansAlignWithCharacters(spans), !hasInlineDiff(spans) else { return nil }
        return spans
    }

    private static func readLink(_ scalars: [Unicode.Scalar], at index: inout Int, forDiscussion: Bool) -> [Span]? {
        let labelStart = index + 1
        var end = labelStart
        while end < scalars.count, scalars[end] != "]" {
            switch scalars[end] {
            case "\n", "[":
                return nil
            case "\\" where end + 1 < scalars.count && isASCIIPunctuation(scalars[end + 1]):
                end += 2
            case "`":
                let openingEnd = endOfRun(scalars, from: end)
                guard readCodeSpan(scalars, at: &end, openingEnd: openingEnd) != nil else { return nil }
            default:
                end += 1
            }
        }
        guard end + 1 < scalars.count, scalars[end + 1] == "(",
              var spans = parseProse(String(String.UnicodeScalarView(scalars[labelStart..<end])),
                                     allowsLinks: false, forDiscussion: forDiscussion),
              !spans.isEmpty else { return nil }
        var targetEnd = end + 2
        guard let target = readLinkTarget(scalars, at: &targetEnd),
              linkDestination(target) != nil else { return nil }
        for i in spans.indices {
            spans[i].link = target
        }
        index = targetEnd
        return spans
    }

    private static func readLinkTarget(_ scalars: [Unicode.Scalar], at index: inout Int) -> String? {
        guard index < scalars.count else { return nil }
        if scalars[index] == "<" {
            let start = index + 1
            guard let close = scalars[start...].firstIndex(of: ">"),
                  close + 1 < scalars.count, scalars[close + 1] == ")" else { return nil }
            index = close + 2
            return String(String.UnicodeScalarView(scalars[start..<close]))
        }
        let start = index
        var depth = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == ")" && depth == 0 {
                let end = index
                index += 1
                return String(String.UnicodeScalarView(scalars[start..<end]))
            }
            guard !scalar.properties.isWhitespace else { return nil }
            if scalar == "(" { depth += 1 }
            if scalar == ")" { depth -= 1 }
            index += 1
        }
        return nil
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
            // Keep an escaped issue reference in source so its escape survives editing.
            if next == "#", index + 2 < scalars.count, (48...57).contains(scalars[index + 2].value) { return false }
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

    private static func hasUnsupportedInline(_ text: String, forDiscussion: Bool) -> Bool {
        // A published note can show provider references as inert text.
        matches(providerMarkup, in: text) || (!forDiscussion && matches(providerReferences, in: text))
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
        guard let closing = closingCodeDelimiter(scalars, openingEnd: openingEnd, width: openingEnd - index) else { return nil }
        let end = closing.upperBound
        // GitLab and GitHub also render dollar-wrapped backticks as math.
        if index > 0, scalars[index - 1] == "$", end < scalars.count, scalars[end] == "$" { return nil }
        var contents = scalars[openingEnd..<closing.lowerBound]
        if contents.first == " ", contents.last == " ", contents.contains(where: { $0 != " " }) {
            contents = contents.dropFirst().dropLast()
        }
        let text = String(String.UnicodeScalarView(contents))
        // GitLab can display a color swatch beside these inline code forms.
        guard !matches(colorSyntax, in: text) else { return nil }
        index = end
        return Span(text: text, style: .inlineCode)
    }

    private static func closingCodeDelimiter(_ scalars: [Unicode.Scalar], openingEnd: Int, width: Int) -> Range<Int>? {
        var cursor = openingEnd
        while cursor < scalars.count, scalars[cursor] != "\n" {
            guard scalars[cursor] == "`" else {
                cursor += 1
                continue
            }
            let runEnd = endOfRun(scalars, from: cursor)
            if runEnd - cursor == width { return cursor..<runEnd }
            cursor = runEnd
        }
        return nil
    }

    private static func readEmphasis(
        _ scalars: [Unicode.Scalar], at index: inout Int, openingEnd: Int, forDiscussion: Bool
    ) -> Span? {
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
                      !hasUnsupportedInline(contents, forDiscussion: forDiscussion) else { return nil }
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
                append(span.text, style: span.style, link: span.link, to: &normalized)
            case .bold, .italic, .boldItalic:
                // Markdown emphasis needs non-whitespace immediately inside the delimiters.
                let scalars = span.text.unicodeScalars
                let leading = scalars.prefix(while: \.properties.isWhitespace)
                let remainder = scalars.dropFirst(leading.count)
                let trailingCount = remainder.reversed().prefix(while: \.properties.isWhitespace).count
                append(String(leading), style: .plain, link: span.link, to: &normalized)
                append(String(remainder.dropLast(trailingCount)), style: span.style, link: span.link, to: &normalized)
                append(String(remainder.suffix(trailingCount)), style: .plain, link: span.link, to: &normalized)
            }
        }
        return normalized
    }

    private static func normalizedHeading(_ spans: [Span]) -> [Span] {
        // ATX headings discard ASCII spaces and tabs outside inline markup.
        var normalized = normalizedProse(spans)
        if let first = normalized.first, first.style == .plain, first.link == nil {
            let text = first.text.unicodeScalars.drop(while: headingWhitespace.contains)
            if text.isEmpty { normalized.removeFirst() } else { normalized[0].text = String(text) }
        }
        if let last = normalized.last, last.style == .plain, last.link == nil {
            let scalars = last.text.unicodeScalars
            let trailing = scalars.reversed().prefix(while: headingWhitespace.contains).count
            let text = scalars.dropLast(trailing)
            if text.isEmpty { normalized.removeLast() } else { normalized[normalized.count - 1].text = String(text) }
        }
        return normalized
    }

    private static func sameLink(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.utf8.elementsEqual(rhs.utf8)
        default: false
        }
    }

    private static func append(_ text: String, style: Style, link: String? = nil, to spans: inout [Span]) {
        guard !text.isEmpty else { return }
        if style != .inlineCode, spans.last?.style == style, sameLink(spans.last?.link, link) {
            spans[spans.count - 1].text += text
        } else {
            spans.append(Span(text: text, style: style, link: link))
        }
    }

    private static func serializeProse(_ spans: [Span]) -> String? {
        serializeInline(spans)?.components(separatedBy: "\n").map(escapeLiteralBlockMarker).joined(separator: "\n")
    }

    private static func serializeInline(_ spans: [Span]) -> String? {
        var source = ""
        var index = spans.startIndex
        while index < spans.endIndex {
            if let target = spans[index].link {
                let linked = spans[index...].prefix { sameLink($0.link, target) }
                let label = linked.map { Span(text: $0.text, style: $0.style) }
                guard linkDestination(target) != nil, let text = serializeInline(label),
                      !text.unicodeScalars.contains("\n") else { return nil }
                let destination = target.contains("(") || target.contains(")") ? "<" + target + ">" : target
                if source.unicodeScalars.last == "!" {
                    source.unicodeScalars.insert("\\", at: source.unicodeScalars.index(before: source.endIndex))
                }
                source += "[" + text + "](" + destination + ")"
                index = linked.endIndex
                continue
            }
            let emphasis = spans[index...].prefix { $0.link == nil && emphasisWidth($0.style) > 0 }
            if emphasis.isEmpty {
                guard let markup = serialize(spans[index]) else { return nil }
                source += markup
                index += 1
            } else {
                // Adjacent emphasis runs need different delimiters. Use asterisks last when an underscore
                // would be intraword at the right edge.
                let next = spans.dropFirst(emphasis.endIndex).first
                let startsWithUnderscore = emphasis.count.isMultiple(of: 2) && next?.link == nil && next?.style == .plain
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
        return source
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
