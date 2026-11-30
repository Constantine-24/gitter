import Foundation
import GitCore

struct GitHubReviewClient: HostedReviewClient {
    let http: HostedHTTPClient

    func identity() async throws -> HostedIdentity {
        let user = try Self.decode(User.self, from: await http.request("GET", path: ["user"]))
        guard user.id > 0, !user.login.isEmpty else { throw HostedReviewError.invalidResponse }
        return HostedIdentity(id: String(user.id), username: user.login)
    }

    func openRequests(in project: HostedProject) async throws -> [HostedRequest] {
        try http.validateProject(project)
        let target = try Target(project)
        let pulls: [Pull] = try await pages(path: target.pulls, query: [URLQueryItem(name: "state", value: "open")])
        var seen = Set<Int>()
        return try pulls.compactMap { pull in
            try target.validate(pull)
            guard pull.isOpen, seen.insert(pull.number).inserted else { return nil }
            return pull.request(in: target)
        }
    }

    func snapshot(in project: HostedProject, number: Int) async throws -> HostedReviewSnapshot {
        try http.validateProject(project)
        let target = try Target(project)
        let reviewer = try await identity()
        let before = try await pull(in: target, number: number)
        let files = try await files(in: target, number: number)
        let comments: [Comment] = try await pages(path: target.path(number) + ["comments"])
        let reviews: [ReviewSummary] = try await pages(path: target.path(number) + ["reviews"])
        let roots = Self.verifiedRoots(comments)
        let metadata = before.isOpen && before.base.repo?.permissions?.pull != false
            ? await GitHubReviewThreads(http: http).resolutions(owner: target.components[0], repo: target.components[1],
                number: number, accountID: reviewer.id, rootNodeIDs: roots.compactMap(\.nodeID))
            : [:]
        let after = try await pull(in: target, number: number)
        guard before.matchesReviewState(of: after) else { throw HostedReviewError.revisionChanged }
        let filesIncomplete = after.changedFiles.map { files.count < $0 } ?? (files.count == Self.fileLimit)

        let inline = Self.discussions(comments, files: files, revision: after.revision)
        var seenReviews = Set<Int>()
        let summaries = reviews.compactMap { review -> HostedDiscussion? in
            guard seenReviews.insert(review.id).inserted else { return nil }
            return review.discussion(revision: after.revision)
        }
        var threadActions: [String: HostedThreadActions] = [:]
        if after.isOpen, after.base.repo?.permissions?.pull != false {
            let nodeCounts = Dictionary(comments.compactMap(\.nodeID).map { ($0, 1) }, uniquingKeysWith: +)
            for root in roots {
                let resolution = root.nodeID.flatMap { nodeCounts[$0] == 1 ? metadata[$0] : nil }
                threadActions[String(root.id)] = HostedThreadActions(
                    target: .init(project: project, number: number, id: .gitHub(rootCommentID: root.id)),
                    resolution: resolution)
            }
        }
        return HostedReviewSnapshot(request: after.request(in: target), revision: after.revision,
            files: files, discussions: inline + summaries, verdicts: after.verdicts(for: reviewer),
            filesIncomplete: filesIncomplete, threadActions: threadActions)
    }

    func mutateThread(_ operation: HostedThreadOperation, on actions: HostedThreadActions, accountID: String) async throws {
        let scope = actions.target
        try http.validateProject(scope.project)
        let target = try Target(scope.project)
        guard scope.number > 0, case let .gitHub(rootCommentID) = scope.id, rootCommentID > 0 else {
            throw HostedReviewError.invalidEndpoint
        }
        switch operation {
        case let .reply(text):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw HostedReviewError.unsupported
            }
            guard let reviewer = Int(accountID), reviewer > 0 else { throw HostedReviewError.credentials }
            let pullPath = target.path(scope.number)
            let pullURL = try HostedHTTPClient.apiURL(provider: .gitHub, baseURL: scope.project.baseURL, path: pullPath)
            let payload = try JSONEncoder().encode(ReplyBody(body: text))
            let response = try await http.dispatchThreadMutation(
                "POST", path: pullPath + ["comments", String(rootCommentID), "replies"], body: payload)
            guard response.status == 201, let reply = try? Self.decode(PostedReply.self, from: response),
                  reply.id > 0, reply.id != rootCommentID, reply.inReplyToID == rootCommentID,
                  reply.user.id == reviewer, reply.body.utf8.elementsEqual(text.utf8),
                  reply.pullRequestURL.lowercased() == pullURL.absoluteString.lowercased()
            else { throw HostedReviewError.ambiguous }
        case let .setResolved(desired):
            guard actions.canSetResolved(desired), let id = actions.resolution?.gitHubThreadID, !id.isEmpty else {
                throw HostedReviewError.unsupported
            }
            try await GitHubReviewThreads(http: http).setResolved(desired, threadID: id)
        }
    }

    func submit(in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft],
                summary: String, verdict: HostedVerdict) async throws -> HostedSubmission {
        try http.validateProject(project)
        let target = try Target(project)
        let hasSummary = !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard verdict == .approve || hasSummary else { throw HostedReviewError.unavailable }
        guard drafts.allSatisfy({ $0.revision == revision }) else { throw HostedReviewError.revisionChanged }
        guard Set(drafts.map(\.id)).count == drafts.count else { throw HostedReviewError.draftsChanged }

        let reviewer = try await identity()
        let before = try await pull(in: target, number: number)
        try before.validateSubmission(revision: revision, verdict: verdict, reviewer: reviewer)

        var comments: [Review.Comment] = []
        if !drafts.isEmpty {
            let filesByPath = Self.index(try await files(in: target, number: number))
            let after = try await pull(in: target, number: number)
            guard before.matchesReviewState(of: after) else { throw HostedReviewError.revisionChanged }
            try after.validateSubmission(revision: revision, verdict: verdict, reviewer: reviewer)
            comments = try drafts.map { try Self.reviewComment(for: $0, filesByPath: filesByPath) }
        }

        let review = Review(commitID: revision.head, body: hasSummary ? summary : nil,
            event: Self.event(for: verdict), comments: comments)
        let body = try JSONEncoder().encode(review)
        try Task.checkCancellation()
        do {
            let result = try Self.decode(PostedReview.self,
                from: await http.request("POST", path: target.path(number) + ["reviews"], body: body))
            guard result.id > 0, result.commitID == revision.head, result.state == Self.postedState(for: verdict)
            else { throw HostedReviewError.ambiguous }
            return HostedSubmission(feedbackPublished: hasSummary || !comments.isEmpty, verdictApplied: true)
        } catch let error as HostedHTTPError {
            switch error.status {
            case 401: throw HostedReviewError.credentials
            case 403: throw HostedReviewError.permissionDenied
            case 404: throw HostedReviewError.unavailable
            case 400, 409, 410, 415, 422, 429: throw error
            default: throw HostedReviewError.ambiguous
            }
        } catch {
            // Once the request was sent, even cancellation can arrive after GitHub saved the review.
            throw HostedReviewError.ambiguous
        }
    }

    private func pull(in target: Target, number: Int) async throws -> Pull {
        guard number > 0 else { throw HostedReviewError.invalidEndpoint }
        let pull = try Self.decode(Pull.self, from: await http.request("GET", path: target.path(number)))
        try target.validate(pull)
        guard pull.number == number else { throw HostedReviewError.invalidResponse }
        return pull
    }

    private func files(in target: Target, number: Int) async throws -> [HostedFile] {
        let files: [File] = try await pages(path: target.path(number) + ["files"],
            pageLimit: Self.fileLimit / Self.pageSize)
        var seen = Set<Data>()
        return try files.map { file in
            guard !file.filename.isEmpty, seen.insert(Data(file.filename.utf8)).inserted else {
                throw HostedReviewError.invalidResponse
            }
            return file.hostedFile
        }
    }

    private static let pageSize = 100
    // GitHub's List pull request files endpoint stops at 3,000 even when changed_files is higher.
    private static let fileLimit = 3_000

    private func pages<Item: Decodable>(path: [String], query: [URLQueryItem] = [], pageLimit: Int? = nil)
        async throws -> [Item] {
        var page = 1
        var items: [Item] = []
        while true {
            let response = try await http.request("GET", path: path, query: query + [
                URLQueryItem(name: "per_page", value: String(Self.pageSize)),
                URLQueryItem(name: "page", value: String(page)),
            ])
            let batch = try Self.decode([Item].self, from: response)
            guard batch.count <= Self.pageSize else { throw HostedReviewError.invalidResponse }
            items.append(contentsOf: batch)

            if page == pageLimit { return items }
            guard let next = Self.nextLink(in: response.header("Link")) else { return items }
            // GitHub can use repository-ID URLs in Link. Only take the page number and keep our route.
            guard !batch.isEmpty, page < Int.max,
                  URLComponents(string: next)?.queryItems?.first(where: { $0.name == "page" })?.value == String(page + 1)
            else { throw HostedReviewError.invalidResponse }
            page += 1
        }
    }

    private static func nextLink(in header: String?) -> String? {
        for link in header?.split(separator: ",") ?? [] {
            let attributes = link.split(separator: ";").dropFirst()
            if attributes.contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == #"rel="next""# }) {
                guard let start = link.firstIndex(of: "<"), let end = link.firstIndex(of: ">"), start < end else { return "" }
                return String(link[link.index(after: start)..<end])
            }
        }
        return nil
    }

    private static func decode<T: Decodable>(_ type: T.Type, from response: HostedHTTPResponse) throws -> T {
        guard let result = try? JSONDecoder().decode(type, from: response.data) else {
            throw HostedReviewError.invalidResponse
        }
        return result
    }

    private static func index(_ files: [HostedFile]) -> [Data: HostedFile] {
        Dictionary(uniqueKeysWithValues: files.map { (Data($0.displayPath.utf8), $0) })
    }

    private static func verifiedRoots(_ comments: [Comment]) -> [Comment] {
        let counts = Dictionary(comments.map { ($0.id, 1) }, uniquingKeysWith: +)
        return comments.filter { $0.inReplyToID == nil && $0.id > 0 && counts[$0.id] == 1 }
    }

    private static func discussions(_ comments: [Comment], files: [HostedFile],
                                    revision: HostedRevision) -> [HostedDiscussion] {
        var seen = Set<Int>()
        let ordered = comments.filter { seen.insert($0.id).inserted }
        let filesByPath = index(files)
        var locations: [Int: Comment.Location] = [:]
        // A reply can arrive before the original comment when collecting pages.
        for root in ordered where root.inReplyToID == nil {
            locations[root.id] = root.location(in: filesByPath[Data(root.path.utf8)], revision: revision)
        }
        return ordered.map { $0.discussion(at: locations[$0.threadID]) }
    }

    private static func reviewComment(for draft: HostedDraft, filesByPath: [Data: HostedFile]) throws -> Review.Comment {
        guard !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let anchor = draft.anchor, let path = anchor.newPath ?? anchor.oldPath,
              let file = filesByPath[Data(path.utf8)],
              pathBytes(anchor.oldPath) == pathBytes(file.oldPath), pathBytes(anchor.newPath) == pathBytes(file.newPath),
              file.parsedDiff?.hunks.contains(where: { hunk in
                  hunk.lines.contains { line in
                      line.kind != .noNewline && line.oldNumber == anchor.oldLine && line.newNumber == anchor.newLine
                  }
              }) == true, let line = anchor.newLine ?? anchor.oldLine, line > 0 else {
            throw HostedReviewError.draftsChanged
        }
        return Review.Comment(path: file.displayPath, body: draft.body, line: line, side: anchor.newLine == nil ? "LEFT" : "RIGHT")
    }

    private static func pathBytes(_ path: String?) -> Data? { path.map { Data($0.utf8) } }

    private static func event(for verdict: HostedVerdict) -> String {
        switch verdict {
        case .comment: "COMMENT"
        case .approve: "APPROVE"
        case .requestChanges: "REQUEST_CHANGES"
        }
    }

    private static func postedState(for verdict: HostedVerdict) -> String {
        switch verdict {
        case .comment: "COMMENTED"
        case .approve: "APPROVED"
        case .requestChanges: "CHANGES_REQUESTED"
        }
    }

    private struct Target {
        private static let webBase = URL(string: "https://github.com")!
        let components: [String]

        init(_ project: HostedProject) throws {
            let parts = project.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard project.provider == .gitHub, project.baseURL == Self.webBase, parts.count == 2,
                  parts.allSatisfy({ part in
                      !part.isEmpty && part != "." && part != ".." && part.utf8.allSatisfy {
                          (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
                      }
                  }) else { throw HostedReviewError.invalidEndpoint }
            components = parts
        }

        var pulls: [String] { ["repos"] + components + ["pulls"] }

        func path(_ number: Int) -> [String] { pulls + [String(number)] }

        func webURL(_ number: Int) -> URL {
            Self.webBase.appending(path: (components + ["pull", String(number)]).joined(separator: "/"))
        }

        func validate(_ pull: Pull) throws {
            guard pull.number > 0, pull.base.repo?.fullName.lowercased() == components.joined(separator: "/").lowercased(),
                  Self.validSHA(pull.base.sha), Self.validSHA(pull.head.sha),
                  (pull.changedFiles ?? 0) >= 0 else { throw HostedReviewError.invalidResponse }
        }

        private static func validSHA(_ sha: String) -> Bool {
            sha.utf8.count == 40 && sha.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    private struct User: Decodable {
        let id: Int
        let login: String
    }

    private struct Pull: Decodable {
        struct Ref: Decodable {
            struct Repo: Decodable {
                struct Permissions: Decodable { let pull: Bool? }

                let fullName: String
                let permissions: Permissions?
                enum CodingKeys: String, CodingKey { case fullName = "full_name", permissions }
            }

            let sha: String
            let ref: String
            let repo: Repo?
        }

        let number: Int
        let title: String
        let user: User?
        let state: String
        let draft: Bool?
        let changedFiles: Int?
        let base: Ref
        let head: Ref
        enum CodingKeys: String, CodingKey {
            case number, title, user, state, draft, base, head
            case changedFiles = "changed_files"
        }

        var isOpen: Bool { state == "open" }
        var revision: HostedRevision { HostedRevision(base: base.sha, head: head.sha, start: nil) }

        func request(in target: Target) -> HostedRequest {
            HostedRequest(number: number, title: title, author: user?.login ?? GitHubReviewWording.unknownAuthor,
                sourceBranch: head.ref, targetBranch: base.ref, isDraft: draft == true, isOpen: isOpen,
                webURL: target.webURL(number))
        }

        func matchesReviewState(of other: Pull) -> Bool {
            revision == other.revision && state == other.state && draft == other.draft && changedFiles == other.changedFiles
                && base.ref == other.base.ref && head.ref == other.head.ref
        }

        func verdicts(for reviewer: HostedIdentity) -> Set<HostedVerdict> {
            guard isOpen, base.repo?.permissions?.pull != false else { return [] }
            return user.map { String($0.id) } == reviewer.id ? [.comment] : [.comment, .approve, .requestChanges]
        }

        func validateSubmission(revision: HostedRevision, verdict: HostedVerdict, reviewer: HostedIdentity) throws {
            guard self.revision == revision else { throw HostedReviewError.revisionChanged }
            guard isOpen else { throw HostedReviewError.unavailable }
            guard verdicts(for: reviewer).contains(verdict) else { throw HostedReviewError.permissionDenied }
        }
    }

    private struct File: Decodable {
        let filename: String
        let previousFilename: String?
        let status: String
        let additions: Int
        let deletions: Int
        let patch: String?
        enum CodingKeys: String, CodingKey {
            case filename, status, additions, deletions, patch
            case previousFilename = "previous_filename"
        }

        var hostedFile: HostedFile {
            let oldPath: String?
            let newPath: String?
            let kind: FileDiffKind
            switch status {
            case "added": (oldPath, newPath, kind) = (nil, filename, .added)
            case "removed": (oldPath, newPath, kind) = (filename, nil, .deleted)
            case "renamed": (oldPath, newPath, kind) = (previousFilename, filename, .renamed)
            case "copied": (oldPath, newPath, kind) = (previousFilename, filename, .copied)
            default: (oldPath, newPath, kind) = (filename, filename, .modified)
            }

            let file = HostedFile(oldPath: oldPath, newPath: newPath, kind: kind, patch: patch)
            if let diff = file.parsedDiff, ["added", "removed", "renamed", "copied", "modified", "changed"].contains(status),
               !((kind == .renamed || kind == .copied) && (oldPath?.isEmpty ?? true)) {
                var added = 0
                var removed = 0
                for line in diff.hunks.lazy.flatMap(\.lines) {
                    if line.kind == .added { added += 1 }
                    if line.kind == .removed { removed += 1 }
                }
                if added == additions, removed == deletions { return file }
            }
            return HostedFile(oldPath: oldPath, newPath: newPath, kind: kind, patch: nil,
                omission: GitHubReviewWording.patchUnavailable)
        }
    }

    private struct Comment: Decodable {
        let id: Int
        let nodeID: String?
        let user: User?
        let body: String
        let path: String
        let line: Int?
        let side: String?
        let commitID: String
        let subjectType: String?
        let inReplyToID: Int?
        enum CodingKeys: String, CodingKey {
            case id, user, body, path, line, side
            case commitID = "commit_id", subjectType = "subject_type"
            case inReplyToID = "in_reply_to_id", nodeID = "node_id"
        }

        struct Location {
            let anchor: HostedLineAnchor?
            let revision: HostedRevision?
            let isOutdated: Bool
        }

        var threadID: Int { inReplyToID ?? id }

        func location(in file: HostedFile?, revision: HostedRevision) -> Location {
            let outdated = commitID != revision.head || (line == nil && subjectType != "file")
            let anchor = outdated || subjectType == "file" ? nil : anchor(in: file)
            return Location(anchor: anchor, revision: outdated ? nil : revision, isOutdated: outdated)
        }

        func discussion(at location: Location?) -> HostedDiscussion {
            return HostedDiscussion(id: String(id), author: user?.login ?? GitHubReviewWording.unknownAuthor,
                body: body, anchor: location?.anchor, revision: location?.revision,
                isOutdated: location?.isOutdated ?? false, threadID: String(threadID), hasDiffLocation: true)
        }

        private func anchor(in file: HostedFile?) -> HostedLineAnchor? {
            guard let file, let line, line > 0, let side, side == "LEFT" || side == "RIGHT",
                  let match = file.parsedDiff?.hunks.lazy.flatMap(\.lines).first(where: {
                      side == "LEFT" ? $0.oldNumber == line : $0.newNumber == line
                  }) else { return nil }
            return HostedLineAnchor(oldPath: file.oldPath, newPath: file.newPath,
                oldLine: match.oldNumber, newLine: match.newNumber)
        }
    }

    private struct ReviewSummary: Decodable {
        let id: Int
        let state: String
        let body: String?
        let user: User?
        let commitID: String?
        let submittedAt: String?
        enum CodingKeys: String, CodingKey {
            case id, state, body, user
            case commitID = "commit_id", submittedAt = "submitted_at"
        }

        func discussion(revision: HostedRevision) -> HostedDiscussion? {
            guard state != "PENDING", submittedAt != nil, let body,
                  !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let outdated = commitID != revision.head
            return HostedDiscussion(id: "review-\(id)", author: user?.login ?? GitHubReviewWording.unknownAuthor,
                body: body, anchor: nil, revision: outdated ? nil : revision, isOutdated: outdated)
        }
    }

    private struct Review: Encodable {
        struct Comment: Encodable {
            let path: String
            let body: String
            let line: Int
            let side: String
        }

        let commitID: String
        let body: String?
        let event: String
        let comments: [Comment]
        enum CodingKeys: String, CodingKey { case commitID = "commit_id", body, event, comments }
    }

    private struct ReplyBody: Encodable { let body: String }

    private struct PostedReply: Decodable {
        struct Author: Decodable { let id: Int }

        let id: Int
        let body: String
        let user: Author
        let inReplyToID: Int
        let pullRequestURL: String

        enum CodingKeys: String, CodingKey {
            case id, body, user
            case inReplyToID = "in_reply_to_id", pullRequestURL = "pull_request_url"
        }
    }

    private struct PostedReview: Decodable {
        let id: Int
        let state: String
        let commitID: String
        enum CodingKeys: String, CodingKey { case id, state, commitID = "commit_id" }
    }
}

private enum GitHubReviewWording {
    static let patchUnavailable = "GitHub did not provide a complete text diff for this file."
    static let unknownAuthor = "Unknown author"
}
