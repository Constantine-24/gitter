import Foundation

struct GitHubReviewThreads {
    let http: HostedHTTPClient

    func resolutions(owner: String, repo: String, number: Int, accountID: String, rootNodeIDs: [String])
        async -> [String: HostedThreadActions.Resolution] {
        guard rootNodeIDs.contains(where: { !$0.isEmpty }) else { return [:] }
        let requested = Set(rootNodeIDs.filter { !$0.isEmpty })
        var nodes: [Thread] = []
        var cursor: String?
        var seenCursors = Set<String>()
        // Bound supplementary requests even when a PR has many old threads.
        for _ in 0..<4 {
            let variables = ReadVariables(owner: owner, repo: repo, number: number, cursor: cursor)
            guard let response: ReadResponse = try? await query(Self.threadQuery, variables: variables),
                  response.viewer?.databaseId.map(String.init) == accountID,
                  let repository = response.repository,
                  repository.nameWithOwner.lowercased() == "\(owner)/\(repo)".lowercased(),
                  let pullRequest = repository.pullRequest, pullRequest.number == number,
                  let page = pullRequest.reviewThreads, let entries = page.nodes, entries.count <= 50
            else { return [:] }
            nodes.append(contentsOf: entries.compactMap { $0 })
            guard page.pageInfo.hasNextPage else { break }
            guard let next = page.pageInfo.endCursor, !next.isEmpty, seenCursors.insert(next).inserted
            else { return [:] }
            cursor = next
        }
        let threadCounts = Dictionary(nodes.compactMap { $0.id.map { ($0, 1) } }, uniquingKeysWith: +)
        let byRoot = Dictionary(grouping: nodes.compactMap { thread -> (String, Thread)? in
            guard let root = thread.comments?.nodes?.first.flatMap({ $0 })?.id, requested.contains(root)
            else { return nil }
            return (root, thread)
        }, by: \.0)
        return byRoot.compactMapValues { matches in
            guard matches.count == 1, let node = matches.first?.1,
                  let id = node.id, !id.isEmpty, threadCounts[id] == 1, let resolved = node.isResolved
            else { return nil }
            return .init(gitHubThreadID: id, isResolved: resolved,
                         canResolve: !resolved && node.viewerCanResolve == true,
                         canReopen: resolved && node.viewerCanUnresolve == true)
        }
    }

    func setResolved(_ desired: Bool, threadID: String) async throws {
        let field = desired ? "resolveReviewThread" : "unresolveReviewThread"
        let query = "mutation($id: ID!) { \(field)(input: {threadId: $id}) { thread { id isResolved } } }"
        let body = try JSONEncoder().encode(Query(query: query, variables: ["id": threadID]))
        let response = try await http.dispatchThreadMutation("POST", path: ["graphql"], body: body)
        guard response.status == 200, let parsed = try? Self.decode(WriteResponse.self, response: response),
              let result = desired ? parsed.resolveReviewThread : parsed.unresolveReviewThread,
              result.thread?.id == threadID, result.thread?.isResolved == desired
        else { throw HostedReviewError.ambiguous }
    }

    private static let threadQuery = """
        query($owner: String!, $repo: String!, $number: Int!, $cursor: String) {
          viewer { databaseId }
          repository(owner: $owner, name: $repo) {
            nameWithOwner
            pullRequest(number: $number) {
              number
              reviewThreads(first: 50, after: $cursor) {
                pageInfo { hasNextPage endCursor }
                nodes {
                  id isResolved viewerCanResolve viewerCanUnresolve
                  comments(first: 1) { nodes { id } }
                }
              }
            }
          }
        }
        """

    private func query<Variables: Encodable, Result: Decodable>(_ query: String, variables: Variables)
        async throws -> Result {
        let body = try JSONEncoder().encode(Query(query: query, variables: variables))
        let response = try await http.request("POST", path: ["graphql"], body: body)
        return try Self.decode(Result.self, response: response)
    }

    private static func decode<Result: Decodable>(_ type: Result.Type, response: HostedHTTPResponse) throws -> Result {
        let envelope = try JSONDecoder().decode(Envelope<Result>.self, from: response.data)
        guard envelope.errors?.isEmpty != false, let data = envelope.data else {
            throw HostedReviewError.invalidResponse
        }
        return data
    }

    private struct Query<Variables: Encodable>: Encodable {
        let query: String
        let variables: Variables
    }

    private struct Envelope<Result: Decodable>: Decodable {
        struct Problem: Decodable { let message: String? }
        let data: Result?
        let errors: [Problem]?
    }

    private struct ReadVariables: Encodable {
        let owner: String
        let repo: String
        let number: Int
        let cursor: String?
    }

    private struct ReadResponse: Decodable {
        struct Viewer: Decodable { let databaseId: Int? }
        struct Repository: Decodable {
            struct PullRequest: Decodable {
                struct Page: Decodable {
                    struct PageInfo: Decodable {
                        let hasNextPage: Bool
                        let endCursor: String?
                    }
                    let pageInfo: PageInfo
                    let nodes: [Thread?]?
                }
                let number: Int
                let reviewThreads: Page?
            }
            let nameWithOwner: String
            let pullRequest: PullRequest?
        }
        let viewer: Viewer?
        let repository: Repository?
    }

    private struct WriteResponse: Decodable {
        struct Result: Decodable {
            struct Thread: Decodable {
                let id: String
                let isResolved: Bool
            }
            let thread: Thread?
        }
        let resolveReviewThread: Result?
        let unresolveReviewThread: Result?
    }

    private struct Thread: Decodable {
        struct Comments: Decodable {
            struct Comment: Decodable { let id: String? }
            let nodes: [Comment?]?
        }
        let id: String?
        let isResolved: Bool?
        let viewerCanResolve: Bool?
        let viewerCanUnresolve: Bool?
        let comments: Comments?
    }
}
