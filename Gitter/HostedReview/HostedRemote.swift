import Foundation
import GitCore

enum HostedRemote {
    static let gitHubBase = URL(string: "https://github.com")!
    static let gitLabBase = URL(string: "https://gitlab.com")!

    static func baseURL(for provider: HostedProvider, input: String) -> URL? {
        guard var parts = components(input), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), validHost(host),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let segments = pathSegments(parts.percentEncodedPath) else { return nil }
        switch provider {
        case .gitHub:
            guard host == "github.com", httpsPort(parts) == 443, segments.isEmpty else { return nil }
        case .gitLab:
            guard host != "github.com", host != "api.github.com" else { return nil }
            if host == "gitlab.com" {
                guard httpsPort(parts) == 443, segments.isEmpty else { return nil }
            }
        }
        parts.scheme = "https"
        parts.host = host
        if parts.port == 443 { parts.port = nil }
        parts.path = segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
        return parts.url
    }

    static func candidates(remotes: [Remote], connections: [HostedConnection]) -> [HostedProject] {
        let endpoints = Set([Endpoint(provider: .gitHub, base: gitHubBase), Endpoint(provider: .gitLab, base: gitLabBase)]
            + connections.compactMap { connection in
                baseURL(for: connection.provider, input: connection.baseURL.absoluteString).map {
                    Endpoint(provider: connection.provider, base: $0)
                }
            })
        var seen: Set<HostedProject> = []
        return remotes.compactMap { remote in
            guard let address = remote.fetchURL, let project = project(for: address, endpoints: endpoints) else { return nil }
            let path = project.provider == .gitHub ? project.path.lowercased() : project.path
            let key = HostedProject(provider: project.provider, baseURL: project.baseURL, path: path)
            return seen.insert(key).inserted ? project : nil
        }
    }

    static func requestNumber(from input: String, in project: HostedProject) -> Int? {
        guard let base = baseURL(for: project.provider, input: project.baseURL.absoluteString),
              let expected = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let pasted = components(input), pasted.scheme?.lowercased() == "https",
              pasted.host?.lowercased() == expected.host, httpsPort(pasted) == httpsPort(expected),
              pasted.user == nil, pasted.password == nil,
              let segments = pathSegments(pasted.percentEncodedPath),
              let prefix = pathSegments(expected.percentEncodedPath), segments.starts(with: prefix) else { return nil }

        let projectSegments = project.path.components(separatedBy: "/")
        let route = project.provider == .gitHub ? ["pull"] : ["-", "merge_requests"]
        let wanted = projectSegments + route
        let diffTab = project.provider == .gitHub ? "files" : "diffs"
        var relative = Array(segments.dropFirst(prefix.count))
        if relative.last == diffTab { relative.removeLast() }
        guard let numberText = relative.popLast(), numberText.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(numberText), number > 0 else { return nil }
        let actual = relative
        let matches = project.provider == .gitHub ? actual.map { $0.lowercased() } == wanted.map { $0.lowercased() } : actual == wanted
        return matches ? number : nil
    }

    private struct Endpoint: Hashable {
        let provider: HostedProvider
        let base: URL
    }

    private static func project(for remote: String, endpoints: Set<Endpoint>) -> HostedProject? {
        guard let parts = remoteComponents(remote), let host = parts.host?.lowercased(), validHost(host),
              let segments = pathSegments(parts.percentEncodedPath) else { return nil }
        let matches = endpoints.compactMap { endpoint -> (endpoint: Endpoint, prefixCount: Int)? in
            guard let base = URLComponents(url: endpoint.base, resolvingAgainstBaseURL: false), host == base.host,
                  parts.scheme?.lowercased() != "https" || httpsPort(parts) == httpsPort(base),
                  let prefix = pathSegments(base.percentEncodedPath), segments.starts(with: prefix) else { return nil }
            return (endpoint, prefix.count)
        }
        guard let longest = matches.map(\.prefixCount).max() else { return nil }
        let preferred = matches.filter { $0.prefixCount == longest }
        // SSH ports do not identify HTTPS ports. Multiple connections with the same path
        // on different HTTPS ports leave the SSH remote ambiguous.
        guard preferred.count == 1, let match = preferred.first else { return nil }
        let endpoint = match.endpoint
        var path = Array(segments.dropFirst(match.prefixCount))
        guard path.count >= 2, endpoint.provider == .gitLab || path.count == 2 else { return nil }
        if let last = path.last, last.hasSuffix(".git") { path[path.count - 1] = String(last.dropLast(4)) }
        guard path.allSatisfy(validPathSegment), endpoint.provider != .gitLab || !path.contains("-") else { return nil }
        return HostedProject(provider: endpoint.provider, baseURL: endpoint.base, path: path.joined(separator: "/"))
    }

    private static func remoteComponents(_ remote: String) -> URLComponents? {
        let input = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed: URLComponents?
        if input.contains("://") {
            parsed = components(input)
        } else if let match = input.wholeMatch(of: /^(?:[a-zA-Z0-9._-]+@)?(\[[0-9a-fA-F:]+\]|[a-zA-Z0-9.-]+):([^\/].*)$/) {
            parsed = components("ssh://\(match.1)/\(match.2)")
        } else {
            return nil
        }
        guard let parsed, parsed.password == nil, parsed.query == nil, parsed.fragment == nil else { return nil }
        switch parsed.scheme?.lowercased() {
        case "https" where parsed.user == nil, "ssh": return parsed
        default: return nil
        }
    }

    private static func components(_ input: String) -> URLComponents? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !text.contains("\\"), let parts = URLComponents(string: text, encodingInvalidCharacters: false),
              parts.port.map({ (1...65535).contains($0) }) != false else { return nil }
        return parts
    }

    private static func httpsPort(_ parts: URLComponents) -> Int { parts.port ?? 443 }

    private static func validHost(_ host: String) -> Bool {
        // URLComponents validates bracketed IPv6 syntax. DNS names use ASCII (including
        // explicit punycode), with no trailing dot or percent-encoded delimiters.
        if host.hasPrefix("["), host.hasSuffix("]") { return true }
        return !host.isEmpty && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            $0.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]*[a-z0-9])?/) != nil
        }
    }

    private static func pathSegments(_ path: String) -> [String]? {
        guard !path.isEmpty, path != "/" else { return [] }
        guard path.hasPrefix("/") else { return nil }
        var segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        if segments.last?.isEmpty == true { segments.removeLast() }
        let decoded = segments.compactMap { $0.removingPercentEncoding }
        guard decoded.count == segments.count, decoded.allSatisfy(validPathSegment) else { return nil }
        return decoded
    }

    private static func validPathSegment(_ value: String) -> Bool {
        value != "." && value != ".." && value.wholeMatch(of: /[a-zA-Z0-9._~-]+/) != nil
    }
}
