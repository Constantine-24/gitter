import Foundation

struct HostedHTTPResponse: Sendable {
    let data: Data
    let headers: [String: String]
    let status: Int

    init(data: Data, headers: [String: String] = [:], status: Int = 200) {
        self.data = data
        self.headers = headers
        self.status = status
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

struct HostedHTTPError: Error, Equatable, Sendable {
    let status: Int
}

struct HostedHTTPClient: Sendable {
    typealias Transport = @Sendable (String, [String], [URLQueryItem], Data?) async throws -> HostedHTTPResponse

    private static let maximumResponseSize = 16 * 1024 * 1024
    private static let unreserved = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-._~")
    private let transport: Transport
    private let endpoint: (provider: HostedProvider, baseURL: URL)?

    init(expectedEndpoint: (provider: HostedProvider, baseURL: URL)? = nil, transport: @escaping Transport) {
        self.endpoint = expectedEndpoint
        self.transport = transport
    }

    init(provider: HostedProvider, baseURL: URL, token: String) throws {
        guard let base = HostedRemote.baseURL(for: provider, input: baseURL.absoluteString) else {
            throw HostedReviewError.invalidEndpoint
        }
        guard Self.isValidToken(token) else { throw HostedReviewError.credentials }

        endpoint = (provider, base)
        transport = { method, path, query, body in
            let url = try Self.apiURL(provider: provider, baseURL: base, path: path, query: query)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            switch provider {
            case .gitHub:
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            case .gitLab:
                request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
            }
            return try await Self.send(request)
        }
    }

    func validateProject(_ project: HostedProject) throws {
        guard let projectBase = HostedRemote.baseURL(for: project.provider, input: project.baseURL.absoluteString) else {
            throw HostedReviewError.invalidEndpoint
        }
        guard let endpoint else { return }
        guard project.provider == endpoint.provider,
              projectBase == HostedRemote.baseURL(for: endpoint.provider, input: endpoint.baseURL.absoluteString) else {
            throw HostedReviewError.invalidEndpoint
        }
    }

    func request(_ method: String, path: [String], query: [URLQueryItem] = [], body: Data? = nil) async throws -> HostedHTTPResponse {
        try Task.checkCancellation()
        do {
            let response = try await transport(method, path, query, body)
            try Task.checkCancellation()
            guard (200..<300).contains(response.status) else { throw HostedHTTPError(status: response.status) }
            guard response.data.count <= Self.maximumResponseSize else { throw HostedReviewError.responseTooLarge }
            return response
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as HostedHTTPError {
            throw error
        } catch let error as HostedReviewError {
            throw error
        } catch {
            throw HostedReviewError.transport
        }
    }

    func dispatchThreadMutation(_ method: String, path: [String], body: Data) async throws -> HostedHTTPResponse {
        try Task.checkCancellation()
        do {
            return try await request(method, path: path, body: body)
        } catch let error as HostedHTTPError {
            switch error.status {
            case 401: throw HostedReviewError.credentials
            case 403: throw HostedReviewError.permissionDenied
            case 404, 405, 410: throw HostedReviewError.unavailable
            case 409: throw HostedReviewError.threadChanged
            case 400, 415, 422, 429: throw error
            default: throw HostedReviewError.ambiguous
            }
        } catch {
            // Cancellation or transport failure can arrive after the provider applied the write.
            throw HostedReviewError.ambiguous
        }
    }

    static func isValidToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func apiURL(provider: HostedProvider, baseURL: URL, path: [String], query: [URLQueryItem] = []) throws -> URL {
        guard let base = HostedRemote.baseURL(for: provider, input: baseURL.absoluteString),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              !path.isEmpty else { throw HostedReviewError.invalidEndpoint }

        let segments = try path.map { segment in
            guard !segment.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !segment.contains("\\"),
                  segment.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                      !$0.isEmpty && $0 != "." && $0 != ".."
                  }), let encoded = segment.addingPercentEncoding(withAllowedCharacters: unreserved),
                  !encoded.isEmpty else { throw HostedReviewError.invalidEndpoint }
            return encoded
        }

        switch provider {
        case .gitHub:
            components.host = "api.github.com"
        case .gitLab:
            components.percentEncodedPath += "/api/v4"
        }
        components.percentEncodedPath += "/" + segments.joined(separator: "/")
        if !query.isEmpty {
            let items = try query.map { item in
                guard let name = item.name.addingPercentEncoding(withAllowedCharacters: unreserved) else {
                    throw HostedReviewError.invalidEndpoint
                }
                guard let value = item.value else { return name }
                guard let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved) else {
                    throw HostedReviewError.invalidEndpoint
                }
                return name + "=" + encoded
            }
            components.percentEncodedQuery = items.joined(separator: "&")
        }
        guard let url = components.url else { throw HostedReviewError.invalidEndpoint }
        return url
    }

    private static func send(_ request: URLRequest) async throws -> HostedHTTPResponse {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }

        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            throw HostedReviewError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else { throw HostedHTTPError(status: response.statusCode) }
        guard response.expectedContentLength <= Int64(maximumResponseSize) else {
            throw HostedReviewError.responseTooLarge
        }

        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumResponseSize else { throw HostedReviewError.responseTooLarge }
            data.append(byte)
        }
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { headers, field in
            if let name = field.key as? String, let value = field.value as? String { headers[name] = value }
        }
        return HostedHTTPResponse(data: data, headers: headers, status: response.statusCode)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration, delegate: HostedRedirectDelegate(), delegateQueue: nil)
    }()
}

private final class HostedRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
