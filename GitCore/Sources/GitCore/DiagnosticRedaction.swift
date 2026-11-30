/// Removes remote userinfo at diagnostic boundaries. Git commands and stored remote configuration
/// still use the original strings.
public enum DiagnosticRedaction {
    public static let redactedAddress = "[redacted address]"

    /// One complete remote address. Nil means its address boundary is ambiguous or malformed,
    /// so callers can show the placeholder or withhold copying.
    public static func address(_ value: String, preservingSSHLogin: Bool = false) -> String? {
        let scalars = Array(value.unicodeScalars)
        guard scalars.contains("@"),
              let start = scalars.firstIndex(where: { !$0.properties.isWhitespace && !isTransparent($0) }),
              scalars[start] != "/"
        else { return value }
        if let remote = remoteURL(in: scalars, startingAt: start) {
            return url(scalars, schemeStart: remote.scheme, authorityStart: remote.authority,
                       preservingSSHLogin: preservingSSHLogin)
        }
        guard !"./~".unicodeScalars.contains(scalars[start]) else { return value }
        return scp(scalars, preservingSSHLogin: preservingSSHLogin)
    }

    private static func url(_ scalars: [Unicode.Scalar], schemeStart: Int, authorityStart: Int,
                            preservingSSHLogin: Bool) -> String? {
        let start = skipMarks(in: scalars, at: authorityStart)
        let end = scalars[start...].firstIndex { "/?\u{23}".unicodeScalars.contains($0) } ?? scalars.count
        let authority = scalars[start..<end]
        let scheme = string(scalars[schemeStart..<authorityStart].filter {
            !isTransparent($0) && !$0.properties.isWhitespace
        }.dropLast(3)).lowercased()
        if authority.isEmpty, scheme == "file" { return string(scalars) }
        let at = authority.lastIndex(of: "@")
        let hostStart = at.map { skipMarks(in: scalars, at: $0 + 1) } ?? start
        let host = scalars[hostStart..<end]
        guard validHost(host, permitsPort: true) else { return nil }

        // A later @domain can mark the end of malformed userinfo when the apparent host
        // has no domain of its own. Look through the path, stopping before a query or fragment.
        let possiblePassword = at.map { scalars[start..<$0].contains(":") }
            ?? (host.contains(":") && end < scalars.count && scalars[end] == "/")
        if possiblePassword, !host.contains("."), !host.contains("["), end < scalars.count,
           hasAnotherHost(in: scalars, after: end) {
            return nil
        }

        guard let at else { return string(scalars) }
        if preservingSSHLogin, ["ssh", "git+ssh", "ssh+git"].contains(scheme),
           login(scalars[start..<at]) {
            return string(scalars)
        }
        return string(scalars[..<start] + scalars[hostStart...])
    }

    private static func hasAnotherHost(in scalars: [Unicode.Scalar], after separator: Int) -> Bool {
        let tail = scalars[(separator + 1)...]
        let segments = if scalars[separator] == "/" {
            tail.prefix { !"?\u{23}".unicodeScalars.contains($0) }.split(separator: "/")
        } else {
            [tail.prefix { !"/?\u{23}".unicodeScalars.contains($0) }]
        }
        return segments.contains { segment in
            guard let at = segment.lastIndex(of: "@"), !segment[..<at].contains("=") else { return false }
            let endpoint = segment[(at + 1)...]
            return endpoint.contains(".") && validHost(endpoint, permitsPort: true)
        }
    }

    private static func scp(_ scalars: [Unicode.Scalar], preservingSSHLogin: Bool) -> String? {
        let segment = scalars.prefix { $0 != "/" }
        guard let firstAt = segment.firstIndex(of: "@") else { return string(scalars) }
        let beforeAt = scalars[..<firstAt]
        guard !beforeAt.isEmpty, beforeAt.count != 1 || beforeAt.first != ":" else { return string(scalars) }
        let hostStart = skipMarks(in: scalars, at: firstAt + 1)
        if hostStart < scalars.count, scalars[hostStart] == "{" {
            return beforeAt.contains(":") ? nil : string(scalars)
        }

        // Find the SSH host before looking at any @ in the remote path.
        if let colon = scpPathSeparator(in: scalars, hostStart: hostStart),
           validHost(scalars[hostStart..<colon], permitsPort: false), colon + 1 < scalars.count {
            return preservingSSHLogin && login(beforeAt) ? string(scalars) : string(scalars[hostStart...])
        }

        guard let at = segment.lastIndex(of: "@") else { return string(scalars) }
        let userinfo = scalars[..<at]
        guard userinfo.contains(":") || at != firstAt else { return string(scalars) }
        let endpoint = skipMarks(in: scalars, at: at + 1)
        let colon = scpPathSeparator(in: scalars, hostStart: endpoint)
        let end = colon ?? scalars.count
        guard validHost(scalars[endpoint..<end], permitsPort: false) else { return nil }
        return string(scalars[endpoint...])
    }

    private static func scpPathSeparator(in scalars: [Unicode.Scalar], hostStart: Int) -> Int? {
        let host = scalars[hostStart...]
        if host.first == "[", let close = host.firstIndex(of: "]") {
            let next = skipMarks(in: scalars, at: close + 1)
            return next < scalars.count && scalars[next] == ":" ? next : nil
        }
        return host.firstIndex(of: ":")
    }

    private static func validHost(_ host: ArraySlice<Unicode.Scalar>, permitsPort: Bool) -> Bool {
        guard !host.isEmpty else { return false }
        let name: ArraySlice<Unicode.Scalar>
        let suffix: ArraySlice<Unicode.Scalar>
        if host.first == "[" {
            guard let close = host.firstIndex(of: "]"), host[..<close].contains(":") else { return false }
            name = host.dropFirst().prefix(upTo: close)
            suffix = host[(close + 1)...]
        } else {
            let colon = host.firstIndex(of: ":") ?? host.endIndex
            name = host[..<colon]
            suffix = host[colon...]
        }
        guard !name.isEmpty, !name.contains(where: {
            $0.properties.isWhitespace || "@/?\u{23}[]'\"<>()\\\u{60}".unicodeScalars.contains($0)
        }) else { return false }
        return suffix.isEmpty || (permitsPort && suffix.first == ":" && suffix.count > 1
            && suffix.dropFirst().allSatisfy { ("0"..."9").contains($0) })
    }

    private static func login(_ userinfo: ArraySlice<Unicode.Scalar>) -> Bool {
        !userinfo.isEmpty && userinfo.allSatisfy {
            !$0.properties.isWhitespace && !isTransparent($0)
                && !"@:/?\u{23}[]'\"<>()\\\u{60}".unicodeScalars.contains($0)
                && $0.properties.generalCategory != .control
        }
    }

    /// Redacts URLs inside quotes as complete addresses. Unquoted candidates stop at
    /// whitespace, keeping the words and separators between independent addresses intact.
    public static func prose(_ text: String) -> String {
        guard text.unicodeScalars.contains("@") else { return text }
        var result = String.UnicodeScalarView()
        var line: [Unicode.Scalar] = []
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                result.append(contentsOf: redactedLine(line).unicodeScalars)
                result.append(scalar)
                line.removeAll(keepingCapacity: true)
            } else {
                line.append(scalar)
            }
        }
        result.append(contentsOf: redactedLine(line).unicodeScalars)
        return String(result)
    }

    private static func redactedLine(_ line: [Unicode.Scalar]) -> String {
        if let denial = sshDenialAddress(in: string(line)) {
            let indentation = string(line.prefix { $0.properties.isWhitespace })
            return indentation + denial.address + redactedText(Array(denial.suffix.unicodeScalars))
        }
        return redactedText(line)
    }

    private static func redactedText(_ line: [Unicode.Scalar]) -> String {
        let closers = QuoteClosers(line)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < line.count {
            let start = skipMarks(in: line, at: index)
            if let end = sgrEnd(in: line, startingAt: start) {
                result.append(contentsOf: line[index..<end])
                index = end
                continue
            }
            if start < line.count, "'\"<".unicodeScalars.contains(line[start]) {
                let opener = line[start]
                let body = skipMarks(in: line, at: start + 1)
                if let end = quoteEnd(in: line, startingAt: body, closing: opener == "<" ? ">" : opener, using: closers) {
                    let raw = line[body..<end]
                    let pathField = proseURL(in: line, startingAt: body) == nil && isPathField(line[..<start])
                    let kept = pathField ? string(raw) : redactedQuote(in: line, startingAt: body, endingAt: end)
                    if pathField || kept != string(raw) {
                        result.append(contentsOf: line[index..<body])
                        result.append(contentsOf: kept.unicodeScalars)
                        result.append(line[end])
                        index = end + 1
                        continue
                    }
                }
            }
            if let url = proseURL(in: line, startingAt: start) {
                let end = urlEnd(in: line, startingAt: url.authority)
                result.append(contentsOf: line[index..<url.start])
                result.append(contentsOf: (address(string(line[url.start..<end])) ?? redactedAddress).unicodeScalars)
                index = end
            } else if start < line.count, !proseDelimiter(line[start]), !controlPrecedesScheme(in: line, at: start) {
                let plainEnd = line[start...].indices.first {
                    proseDelimiter(line[$0]) || sgrEnd(in: line, startingAt: $0) != nil
                } ?? line.count
                let end = scpEnd(in: line, start: start, plainEnd: plainEnd)
                let word = string(line[start..<end])
                let kept = address(word) ?? redactedAddress
                if kept == word || start == index { result.append(contentsOf: line[index..<start]) }
                result.append(contentsOf: kept.unicodeScalars)
                index = end
            } else {
                let end = min(start + 1, line.count)
                result.append(contentsOf: line[index..<end])
                index = end
            }
        }
        return String(result)
    }

    static func sshDenialAddress(in line: String) -> (address: String, suffix: String)? {
        guard let marker = line.range(of: ": Permission denied (publickey") else { return nil }
        let candidate = String(line[..<marker.lowerBound]).trimmingCharacters(in: .whitespaces)
        let kept = address(candidate) ?? redactedAddress
        let hasProse = candidate.contains { $0.isWhitespace || $0 == "'" || $0 == "\"" || $0 == "/" }
        if hasProse {
            // A prefix with an ordinary word after its colon can be SSH debug prose.
            // Only permit punctuation or spaces when they belong to bounded userinfo.
            guard let colon = candidate.firstIndex(of: ":"), let at = candidate.lastIndex(of: "@"),
                  colon < at, !candidate[..<colon].contains(where: \.isWhitespace),
                  !candidate[candidate.index(after: colon)].isWhitespace, kept != candidate
            else { return nil }
        }
        guard !candidate.isEmpty else { return nil }
        return (kept, String(line[marker.lowerBound...]))
    }

    private static func isPathField(_ prefix: ArraySlice<Unicode.Scalar>) -> Bool {
        ["error: pathspec ", "fatal: pathspec ", "fatal: invalid reference: ",
         "error: unable to unlink old ", "error: unable to create file "].contains {
            prefix.drop(while: { $0.properties.isWhitespace }).elementsEqual($0.unicodeScalars)
        }
    }

    // Index literal closing candidates once so an unmatched opener does not rescan the line.
    private struct QuoteClosers {
        private var offsets: [Unicode.Scalar: [Int]] = [:]

        init(_ scalars: [Unicode.Scalar]) {
            for index in scalars.indices where "'\">".unicodeScalars.contains(scalars[index]) {
                let next = skipMarks(in: scalars, at: index + 1)
                if next == scalars.count || proseDelimiter(scalars[next])
                    || ",;.:!?".unicodeScalars.contains(scalars[next])
                    || sgrEnd(in: scalars, startingAt: next) != nil {
                    offsets[scalars[index], default: []].append(index)
                }
            }
        }

        func candidates(for closing: Unicode.Scalar, startingAt start: Int) -> ArraySlice<Int> {
            let positions = offsets[closing, default: []]
            var lower = positions.startIndex
            var upper = positions.endIndex
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if positions[middle] < start { lower = middle + 1 } else { upper = middle }
            }
            return positions[lower...]
        }
    }

    private static func quoteEnd(in scalars: [Unicode.Scalar], startingAt start: Int,
                                 closing: Unicode.Scalar, using closers: QuoteClosers) -> Int? {
        let candidates = closers.candidates(for: closing, startingAt: start)
        guard !candidates.isEmpty else { return nil }
        let body = afterQuotePadding(in: scalars[start...])
        let authority = remoteURL(in: scalars, startingAt: body)?.authority
        return candidates.first { index in
            let next = skipMarks(in: scalars, at: index + 1)
            guard next < scalars.count else { return true }
            guard let authority, index >= authority else { return true }
            let hasHost = urlHasHost(in: scalars, startingAt: authority, endingAt: index)
            if hasHost, scalars[authority..<index].contains(where: { "/?\u{23}".unicodeScalars.contains($0) }) {
                return true
            }

            // An apparent host can be the first part of userinfo. When it is already
            // valid host syntax, require the rest of the address to reach the closing quote.
            let tailStart = afterQuotePadding(in: scalars[next...])
            let tail = scalars[tailStart...].prefix { !$0.properties.isWhitespace && $0 != closing }
            if hasHost, tail.endIndex == scalars.count || scalars[tail.endIndex] != closing { return true }
            let candidate = tail.drop(while: { ",;.:!?".unicodeScalars.contains($0) })
            guard let first = candidate.first, !"'\"<".unicodeScalars.contains(first),
                  proseURL(in: scalars, startingAt: candidate.startIndex) == nil
            else { return true }
            // A slash can be part of malformed userinfo before any host is visible.
            let userinfo = hasHost ? candidate.prefix { !"/?\u{23}".unicodeScalars.contains($0) } : candidate
            return !userinfo.contains("@")
        }
    }

    static func quotedAddress(in text: Substring) -> String? {
        let scalars = Array(text.unicodeScalars)
        guard let open = scalars.firstIndex(of: "'"),
              let close = quoteEnd(in: scalars, startingAt: open + 1, closing: "'", using: QuoteClosers(scalars))
        else { return nil }
        let start = open + 1
        let end = quotedURLBoundary(in: scalars, startingAt: start, endingAt: close)?.end ?? close
        return address(string(scalars[start..<end])) ?? redactedAddress
    }

    private static func redactedQuote(in scalars: [Unicode.Scalar], startingAt start: Int,
                                      endingAt end: Int) -> String {
        var result = ""
        var current = start
        while let boundary = quotedURLBoundary(in: scalars, startingAt: current, endingAt: end) {
            result += address(string(scalars[current..<boundary.end])) ?? redactedAddress
            result += redactedText(Array(scalars[boundary.end..<boundary.next]))
            current = boundary.next
        }
        result += address(string(scalars[current..<end])) ?? redactedAddress
        return result
    }

    // A later scheme at a word boundary identifies another address. Before the first
    // host, whitespace can still belong to userinfo.
    private static func quotedURLBoundary(in scalars: [Unicode.Scalar], startingAt start: Int,
                                          endingAt end: Int) -> (end: Int, next: Int)? {
        let body = afterQuotePadding(in: scalars[start..<end])
        guard let authority = remoteURL(in: scalars, startingAt: body)?.authority,
              authority < end else { return nil }
        var firstSeparator: Int?
        var cursor = authority
        while cursor < end {
            if scalars[cursor].properties.isWhitespace || ",;".unicodeScalars.contains(scalars[cursor]) {
                let next = afterQuotePadding(in: scalars[(cursor + 1)..<end])
                if next < end, let url = proseURL(in: scalars, startingAt: next) {
                    return (firstSeparator ?? cursor, url.start)
                }
                if firstSeparator == nil, urlHasHost(in: scalars, startingAt: authority, endingAt: cursor) {
                    firstSeparator = cursor
                }
                cursor = next
            } else if controlPrecedesScheme(in: scalars, at: cursor),
                      urlHasHost(in: scalars, startingAt: authority, endingAt: cursor) {
                return (cursor, cursor + 1)
            } else {
                cursor += 1
            }
        }
        return nil
    }

    private static func afterQuotePadding(in scalars: ArraySlice<Unicode.Scalar>) -> Int {
        scalars.firstIndex { !$0.properties.isWhitespace && !isTransparent($0) } ?? scalars.endIndex
    }

    private static func urlHasHost(in scalars: [Unicode.Scalar], startingAt start: Int, endingAt end: Int) -> Bool {
        let hostEnd = scalars[start..<end].firstIndex { "/?\u{23}".unicodeScalars.contains($0) } ?? end
        let at = scalars[start..<hostEnd].lastIndex(of: "@")
        let hostStart = skipMarks(in: scalars, at: at.map { $0 + 1 } ?? start)
        return hostStart <= hostEnd && validHost(scalars[hostStart..<hostEnd], permitsPort: true)
    }

    private static func scpEnd(in line: [Unicode.Scalar], start: Int, plainEnd: Int) -> Int {
        guard let colon = line[start..<plainEnd].firstIndex(of: ":"), colon > start,
              login(line[start..<colon]), !line[start..<plainEnd].contains("@")
        else { return plainEnd }
        let end = urlEnd(in: line, startingAt: colon + 1)
        guard end > plainEnd, line[plainEnd..<end].contains("@") else { return plainEnd }
        return end
    }

    private static func urlEnd(in scalars: [Unicode.Scalar], startingAt start: Int) -> Int {
        var end = start
        while end < scalars.count, !scalars[end].properties.isWhitespace {
            if ",;)]'\">".unicodeScalars.contains(scalars[end]),
               proseURL(in: scalars, startingAt: end + 1) != nil { break }
            if var afterSGR = sgrEnd(in: scalars, startingAt: end) {
                while let next = sgrEnd(in: scalars, startingAt: afterSGR) { afterSGR = next }
                let afterClosing = scalars[afterSGR...].drop(while: { "')\">]".unicodeScalars.contains($0) }).startIndex
                let endsAddress = afterClosing == scalars.count || scalars[afterClosing].properties.isWhitespace
                    || proseURL(in: scalars, startingAt: afterSGR) != nil
                if endsAddress, urlHasHost(in: scalars, startingAt: start, endingAt: end) { break }
                end = afterSGR
                continue
            }
            // Keep embedded controls inside userinfo unless the prefix already has a host
            // and another scheme starts immediately after the control.
            if controlPrecedesScheme(in: scalars, at: end),
               urlHasHost(in: scalars, startingAt: start, endingAt: end) { break }
            end += 1
        }
        while end > start, ",;.)'\"<>".unicodeScalars.contains(scalars[end - 1]) { end -= 1 }
        // A ] closing a prose bracket stays outside the address. Keep a matching IPv6 bracket.
        if end > start, scalars[end - 1] == "]", !scalars[start..<end].contains("[") { end -= 1 }
        return end
    }

    private static func controlPrecedesScheme(in scalars: [Unicode.Scalar], at index: Int) -> Bool {
        scalars[index].properties.generalCategory == .control
            && proseURL(in: scalars, startingAt: index + 1) != nil
    }

    private static func proseDelimiter(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || "=;'\"<>()[],\u{60}".unicodeScalars.contains(scalar)
    }

    // An explicit Git transport can wrap a URL, as in https::https://host/repo.
    private static func remoteURL(in scalars: [Unicode.Scalar], startingAt start: Int)
        -> (scheme: Int, authority: Int)? {
        var scheme = start
        while let afterSGR = sgrEnd(in: scalars, startingAt: scheme) { scheme = afterSGR }
        if let authority = schemeEnd(in: scalars, startingAt: scheme) { return (scheme, authority) }
        guard let colon = schemeColon(in: scalars, startingAt: scheme) else { return nil }
        let second = skipMarks(in: scalars, at: colon + 1)
        guard second < scalars.count, scalars[second] == ":" else { return nil }
        let inner = skipMarks(in: scalars, at: second + 1)
        guard let authority = schemeEnd(in: scalars, startingAt: inner) else { return nil }
        return (inner, authority)
    }

    private static func proseURL(in scalars: [Unicode.Scalar], startingAt start: Int)
        -> (start: Int, authority: Int)? {
        if let remote = remoteURL(in: scalars, startingAt: start) { return (start, remote.authority) }
        guard let colon = schemeColon(in: scalars, startingAt: start) else { return nil }
        let afterLabel = skipMarks(in: scalars, at: colon + 1)
        guard let remote = remoteURL(in: scalars, startingAt: afterLabel) else { return nil }
        return (afterLabel, remote.authority)
    }

    // Keep a full ANSI Select Graphic Rendition sequence together as a prose boundary.
    private static func sgrEnd(in scalars: [Unicode.Scalar], startingAt start: Int) -> Int? {
        guard start < scalars.count else { return nil }
        var index = start + 1
        if scalars[start] != "\u{9B}" {
            guard scalars[start] == "\u{1B}", index < scalars.count, scalars[index] == "[" else { return nil }
            index += 1
        }
        while index < scalars.count, (0x30...0x3F).contains(scalars[index].value) { index += 1 }
        return index < scalars.count && scalars[index] == "m" ? index + 1 : nil
    }

    private static func schemeColon(in scalars: [Unicode.Scalar], startingAt start: Int) -> Int? {
        guard start < scalars.count, isASCIILetter(scalars[start]) else { return nil }
        var index = start + 1
        while index < scalars.count,
              isASCIILetter(scalars[index]) || ("0"..."9").contains(scalars[index])
                || "+.-".unicodeScalars.contains(scalars[index]) || isTransparent(scalars[index]) {
            index += 1
        }
        return index < scalars.count && scalars[index] == ":" ? index : nil
    }

    private static func schemeEnd(in scalars: [Unicode.Scalar], startingAt start: Int) -> Int? {
        guard var index = schemeColon(in: scalars, startingAt: start) else { return nil }
        for (offset, separator) in "://".unicodeScalars.enumerated() {
            guard index < scalars.count, scalars[index] == separator else { return nil }
            index += 1
            if offset < 2 { index = skipMarks(in: scalars, at: index) }
        }
        return index
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func skipMarks(in scalars: [Unicode.Scalar], at start: Int) -> Int {
        scalars[start...].firstIndex { !isTransparent($0) } ?? scalars.count
    }

    private static func isTransparent(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .spacingMark, .format: true
        default: scalar.properties.isEmojiModifier
        }
    }

    private static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var value = String.UnicodeScalarView()
        value.append(contentsOf: scalars)
        return String(value)
    }
}

extension DiagnosticRedaction {
    private enum ArgumentRole {
        case literal, address, prose, configAssignment, unparsed
    }

    static func arguments(_ arguments: [String], showing count: Int) -> [String] {
        let roles = argumentRoles(arguments)
        return arguments.prefix(count).enumerated().map { index, value in
            switch roles[index, default: .prose] {
            case .literal: value
            case .address: address(value) ?? redactedAddress
            case .prose: prose(value)
            case .configAssignment: remoteURLAssignment(value) ?? prose(value)
            case .unparsed: remoteURLAssignment(value) ?? prose(address(value) ?? redactedAddress)
            }
        }
    }

    private static func argumentRoles(_ arguments: [String]) -> [Int: ArgumentRole] {
        var roles: [Int: ArgumentRole] = [:]
        var start = 0
        while start < arguments.endIndex, arguments[start].hasPrefix("-") {
            guard arguments[start] == "-c", start + 1 < arguments.endIndex else {
                // An unfamiliar global option may consume the apparent command name.
                // Its remaining operands can still contain complete remote addresses.
                for index in start..<arguments.endIndex { roles[index] = .unparsed }
                return roles
            }
            roles[start + 1] = .configAssignment
            start += 2
        }
        guard start < arguments.endIndex else { return roles }
        let command = arguments[start]
        roles[start] = .literal
        let operands = arguments[(start + 1)...]
        switch command {
        case "cat-file", "rev-parse":
            for index in operands.indices { roles[index] = .literal }
        case "fetch", "push", "ls-remote":
            let positions = positionalArguments(command, operands)
            for index in positions.dropFirst() { roles[index] = .literal }
            let options = operands.prefix { $0 != "--" && $0 != "--end-of-options" }
            if command == "fetch" && (options.contains("--multiple") || options.contains("-m")) {
                for remote in positions { roles[remote] = .address }
            } else if let remote = positions.first, command != "fetch" || !options.contains("--all") {
                roles[remote] = .address
            }
        case "remote":
            // The URL writes take a name and an address after the terminator, with an optional
            // push selector. Renaming has its own progress option before the terminator.
            let options = operands.dropFirst().prefix { $0 != "--" && $0 != "--end-of-options" }
            if options.isEmpty || options.elementsEqual(["--push"]),
               arguments.endIndex - options.endIndex == 3 {
                roles[options.endIndex + 2] = .address
            }
        case "config":
            let positions = positionalArguments(command, operands)
            if let key = positions.first, isRemoteURLKey(arguments[key]),
               let value = positions.dropFirst().first {
                roles[value] = .address
            }
        default:
            if let pathSeparator = operands.firstIndex(of: "--") {
                for index in pathSeparator..<arguments.endIndex { roles[index] = .literal }
            }
        }
        return roles
    }

    private static func positionalArguments(_ command: String, _ arguments: ArraySlice<String>) -> [Int] {
        // Only required, separate values consume the next operand. Optional values such as
        // --recurse-submodules=on-demand are part of the option itself.
        let takesValue: [String] = switch command {
        case "fetch": ["--upload-pack", "--depth", "--deepen", "--shallow-since", "--shallow-exclude",
                       "--server-option", "-o", "--filter", "--jobs", "-j", "--negotiation-tip", "--refmap"]
        case "push": ["--receive-pack", "--exec", "--push-option", "-o"]
        case "ls-remote": ["--upload-pack", "--exec", "--server-option", "-o"]
        default: ["--default", "--type"]
        }
        var result: [Int] = []
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            if argument == "--end-of-options" || argument == "--" {
                result.append(contentsOf: (index + 1)..<arguments.endIndex)
                break
            }
            if !argument.hasPrefix("-") { result.append(index) }
            index += takesValue.contains(argument) ? 2 : 1
        }
        return result
    }

    private static func remoteURLAssignment(_ argument: String) -> String? {
        guard let equals = argument.firstIndex(of: "="),
              isRemoteURLKey(String(argument[..<equals])) else { return nil }
        let value = String(argument[argument.index(after: equals)...])
        return String(argument[...equals]) + (address(value) ?? redactedAddress)
    }

    private static func isRemoteURLKey(_ key: String) -> Bool {
        let key = key.lowercased()
        return key.hasPrefix("remote.") && (key.hasSuffix(".url") || key.hasSuffix(".pushurl"))
    }
}
