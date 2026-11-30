import Foundation
import Testing

@testable import Gitter

@Suite struct GitHubReviewClientTests {
    @Test func listsOpenRequestsAcrossPagesWithoutUsingLinkDestinations() async throws {
        let fixture = GitHubReviewFixture([
            .init(path: "pulls", page: 1, json: "[\(pull())]", headers: [
                "lInK": "<https://unrelated.invalid/path?page=2>; rel=\"next\"",
            ]),
            .init(path: "pulls", page: 2, json: "[\(pull(number: 8))]"),
        ])

        let requests = try await fixture.client.openRequests(in: project)

        #expect(requests.map(\.number) == [7, 8])
        #expect(requests.map(\.webURL.absoluteString) == [
            "https://github.com/upstream/project/pull/7", "https://github.com/upstream/project/pull/8",
        ])
        #expect(requests.first?.sourceBranch == "from-fork")
        #expect(requests.first?.targetBranch == "main")
        #expect(await fixture.requests.allSatisfy { $0.query.contains(URLQueryItem(name: "state", value: "open")) })
    }

    @Test func loadsDiffAndCurrentDiscussionWhilePreservingUnavailableFilesAndOutdatedDiscussion() async throws {
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: reviewer),
            .init(path: "pulls/7", json: pull()),
            .init(path: "pulls/7/files", page: 1, json: "[\(file)]", headers: ["Link": nextPage]),
            .init(path: "pulls/7/files", page: 2, json: "[\(binary),\(truncated)]"),
            .init(path: "pulls/7/comments", page: 1, json: "[\(comment)]", headers: ["Link": nextPage]),
            .init(path: "pulls/7/comments", page: 2, json: "[\(outdatedComment)]"),
            .init(path: "pulls/7/reviews", page: 1, json: "[]"),
            .init(path: "pulls/7", json: pull()),
        ])

        let snapshot = try await fixture.client.snapshot(in: project, number: 7)

        #expect(snapshot.revision == revision)
        #expect(snapshot.files.count == 3)
        let rename = try #require(snapshot.files.first)
        #expect(rename.kind == .renamed)
        #expect(rename.oldPath == "old.swift")
        #expect(rename.newPath == "new.swift")
        #expect(rename.parsedDiff?.hunks.first?.lines.map(\.text) == ["previous", "replacement", "same"])
        #expect(snapshot.files.dropFirst().allSatisfy { $0.parsedDiff == nil && $0.omission != nil })
        #expect(snapshot.filesIncomplete == false)
        #expect(snapshot.discussions.map(\.id) == ["20", "21"])
        #expect(snapshot.discussions.first?.anchor == HostedLineAnchor(
            oldPath: "old.swift", newPath: "new.swift", oldLine: 5, newLine: 5))
        #expect(snapshot.discussions.first?.revision == revision)
        #expect(snapshot.discussions.last?.isOutdated == true)
        #expect(snapshot.discussions.last?.anchor == nil)
        #expect(snapshot.verdicts == [.comment, .approve, .requestChanges])
    }

    @Test(arguments: ["matching", "forbidden", "partial", "wrong-viewer"])
    func authorizesReplyFromRestRootAndResolutionFromExactGraphQLRoot(access: String) async throws {
        let status = access == "forbidden" ? 403 : 200
        let viewer = access == "wrong-viewer" ? 28 : 42
        let root = comment.replacingOccurrences(of: #""id":20"#, with: #""id":20,"node_id":"rest-root""#)
        let reply = #"{"id":24,"body":"First reply","path":"new.swift","commit_id":"\#(headSHA)","in_reply_to_id":20,"node_id":"rest-reply"}"#
        let orphan = #"{"id":25,"body":"Missing root","path":"new.swift","commit_id":"\#(headSHA)","in_reply_to_id":99}"#
        let partial = access == "partial" ? #","errors":[{"message":"partial"}]"# : ""
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: reviewer),
            .init(path: "pulls/7", json: pull()),
            .init(path: "pulls/7/files", page: 1, json: "[]"),
            .init(path: "pulls/7/comments", page: 1, json: "[\(reply),\(root),\(orphan)]"),
            .init(path: "pulls/7/reviews", page: 1, json: "[]"),
            .init(method: "POST", path: "graphql", json: """
                {"data":{"viewer":{"databaseId":\(viewer)},"repository":{"nameWithOwner":"upstream/project","pullRequest":{"number":7,"reviewThreads":{
                    "pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[
                    {"id":"thread-reply","isResolved":true,"viewerCanResolve":false,"viewerCanUnresolve":true,
                     "comments":{"nodes":[{"id":"rest-reply"}]}},
                    {"id":"thread-root","isResolved":false,"viewerCanResolve":true,"viewerCanUnresolve":false,
                     "comments":{"nodes":[{"id":"rest-root"}]}}
                ]}}}}\(partial)}
                """, status: status),
            .init(path: "pulls/7", json: pull()),
        ])

        let snapshot = try await fixture.client.snapshot(in: project, number: 7)

        #expect(snapshot.discussions.map(\.id) == ["24", "20", "25"])
        let actions = try #require(snapshot.threadActions["20"])
        let inline = HostedReviewInlineFeedback(snapshot: snapshot, drafts: [], provider: .gitHub)
        #expect(inline.unavailableThreads.first(where: { $0.id == "20" })?.actions == actions)
        #expect(inline.unavailableThreads.first(where: { $0.id == "99" })?.actions == nil)
        #expect(actions.target == HostedThreadTarget(project: project, number: 7, id: .gitHub(rootCommentID: 20)))
        #expect(snapshot.threadActions["99"] == nil)
        if access == "matching" {
            #expect(actions.resolution == .init(gitHubThreadID: "thread-root", isResolved: false,
                                                canResolve: true, canReopen: false))
        } else {
            #expect(actions.resolution == nil)
        }
    }

    @Test(arguments: ["duplicate-thread", "duplicate-root", "missing-id", "no-permission", "rest-node-collision"])
    func incompleteOrAmbiguousResolutionMetadataDoesNotAffectRestReply(mode: String) async throws {
        let restRoot = comment.replacingOccurrences(of: #""id":20"#, with: #""id":20,"node_id":"rest-root""#)
        let replyNode = mode == "rest-node-collision" ? "rest-root" : "rest-reply"
        let restReply = #"{"id":24,"node_id":"\#(replyNode)","body":"Reply","path":"new.swift","commit_id":"\#(headSHA)","in_reply_to_id":20}"#
        let thread = #"{"id":"thread-A","isResolved":false,"viewerCanResolve":true,"comments":{"nodes":[{"id":"rest-root"}]}}"#
        let nodes: String
        switch mode {
        case "duplicate-thread":
            nodes = thread + "," + thread.replacingOccurrences(of: "rest-root", with: "other-root")
        case "duplicate-root":
            nodes = thread + "," + thread.replacingOccurrences(of: "thread-A", with: "thread-B")
        case "missing-id":
            nodes = thread.replacingOccurrences(of: #""id":"thread-A","#, with: "")
        case "no-permission":
            nodes = thread.replacingOccurrences(of: #""viewerCanResolve":true,"#, with: "")
        default:
            nodes = thread
        }
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: reviewer),
            .init(path: "pulls/7", json: pull()),
            .init(path: "pulls/7/files", page: 1, json: "[]"),
            .init(path: "pulls/7/comments", page: 1, json: "[\(restRoot),\(restReply)]"),
            .init(path: "pulls/7/reviews", page: 1, json: "[]"),
            .init(method: "POST", path: "graphql", json: """
                {"data":{"viewer":{"databaseId":42},"repository":{"nameWithOwner":"upstream/project","pullRequest":{
                    "number":7,"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[\(nodes)]}
                }}}}
                """),
            .init(path: "pulls/7", json: pull()),
        ])

        let snapshot = try await fixture.client.snapshot(in: project, number: 7)
        let actions = try #require(snapshot.threadActions["20"])

        #expect(actions.target.id == .gitHub(rootCommentID: 20))
        #expect(!actions.canSetResolved(true))
        #expect(!actions.canSetResolved(false))
        if mode == "no-permission" {
            #expect(actions.resolution?.isResolved == false)
        } else {
            #expect(actions.resolution == nil)
        }
    }

    @Test(arguments: ["success", "wrong-root", "wrong-account", "wrong-request", "malformed", "cancelled", "forbidden"])
    func validatesOneRestReplyToTheVerifiedNumericRoot(outcome: String) async throws {
        let actions = HostedThreadActions(target: .init(project: project, number: 7, id: .gitHub(rootCommentID: 20)),
                                          resolution: nil)
        let root = outcome == "wrong-root" ? 24 : 20
        let user = outcome == "wrong-account" ? 99 : 42
        let request = outcome == "wrong-request" ? 8 : 7
        let success = #"{"id":25,"body":"A **reply**","in_reply_to_id":\#(root),"user":{"id":\#(user)},"pull_request_url":"https://api.github.com/repos/upstream/project/pulls/\#(request)"}"#
        let fixture = GitHubReviewFixture([
            .init(method: "POST", path: "pulls/7/comments/20/replies", json: outcome == "malformed" ? "{}" : success,
                  status: outcome == "forbidden" ? 403 : 201, cancelled: outcome == "cancelled")
        ])

        if outcome == "success" {
            try await fixture.client.mutateThread(.reply("A **reply**"), on: actions, accountID: "42")
        } else {
            let expected: HostedReviewError = outcome == "forbidden" ? .permissionDenied : .ambiguous
            await #expect(throws: expected) {
                try await fixture.client.mutateThread(.reply("A **reply**"), on: actions, accountID: "42")
            }
        }
        let requests = await fixture.requests
        #expect(requests.map(\.path) == ["repos/upstream/project/pulls/7/comments/20/replies"])
        let data = try #require(requests.first?.body)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(body == ["body": "A **reply**"])
    }

    @Test(arguments: [false, true]) func resolvesOrReopensOnlyTheGraphQLThreadID(desired: Bool) async throws {
        let actions = HostedThreadActions(target: .init(project: project, number: 7, id: .gitHub(rootCommentID: 20)),
            resolution: .init(gitHubThreadID: "thread-A", isResolved: !desired, canResolve: desired, canReopen: !desired))
        let field = desired ? "resolveReviewThread" : "unresolveReviewThread"
        let valid = #"{"data":{"\#(field)":{"thread":{"id":"thread-A","isResolved":\#(desired)}}}}"#
        let partial = String(valid.dropLast()) + #","errors":[{"message":"partial success"}]}"#
        let fixture = GitHubReviewFixture([
            .init(method: "POST", path: "graphql", json: valid),
            .init(method: "POST", path: "graphql", json: partial)
        ])

        try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "42")
        await #expect(throws: HostedReviewError.ambiguous) {
            try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "42")
        }
        let requests = await fixture.requests
        #expect(requests.count == 2)
        let data = try #require(requests.first?.body)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((body["query"] as? String)?.contains(" { \(field)(input:") == true)
        #expect(body["variables"] as? [String: String] == ["id": "thread-A"])
    }

    @Test(arguments: [false, true]) func wrongGraphQLMutationThreadIDIsAmbiguous(desired: Bool) async throws {
        let actions = HostedThreadActions(target: .init(project: project, number: 7, id: .gitHub(rootCommentID: 20)),
            resolution: .init(gitHubThreadID: "expected-thread", isResolved: !desired, canResolve: desired, canReopen: !desired))
        let field = desired ? "resolveReviewThread" : "unresolveReviewThread"
        let wrong = #"{"data":{"\#(field)":{"thread":{"id":"other-thread","isResolved":\#(desired)}}}}"#
        let fixture = GitHubReviewFixture([.init(method: "POST", path: "graphql", json: wrong)])

        await #expect(throws: HostedReviewError.ambiguous) {
            try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "42")
        }
        #expect(await fixture.requests.map(\.path) == ["graphql"])
    }

    @Test func usesForwardGraphQLCursorsAndStopsAtTheSupplementPageLimit() async throws {
        let pages = (1...5).map { page in
            let nodes = page == 2
                ? #"{"id":"matched-thread","isResolved":false,"viewerCanResolve":true,"comments":{"nodes":[{"id":"rest-root"}]}}"#
                : ""
            let json = """
                {"data":{"viewer":{"databaseId":42},"repository":{"nameWithOwner":"upstream/project","pullRequest":{
                    "number":7,"reviewThreads":{"pageInfo":{"hasNextPage":\(page < 5),"endCursor":"cursor-\(page)"},"nodes":[\(nodes)]}
                }}}}
                """
            return GitHubReviewFixture.Reply(method: "POST", path: "graphql", json: json)
        }
        let fixture = GitHubReviewFixture(pages)
        let threads = GitHubReviewThreads(http: fixture.client.http)

        let matches = await threads.resolutions(owner: "upstream", repo: "project", number: 7,
                                               accountID: "42", rootNodeIDs: ["rest-root"])

        #expect(matches["rest-root"]?.gitHubThreadID == "matched-thread")
        let requests = await fixture.requests
        #expect(requests.count == 4)
        let cursors = try requests.map { request in
            let data = try #require(request.body)
            let query = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let variables = try #require(query["variables"] as? [String: Any])
            return variables["cursor"] as? String
        }
        #expect(cursors == [nil, "cursor-1", "cursor-2", "cursor-3"])
    }

    @Test func flagsGitHubsFileLimitEvenWhenThereIsNoNextLink() async throws {
        var replies: [GitHubReviewFixture.Reply] = [
            .init(path: "user", json: reviewer), .init(path: "pulls/7", json: pull(changedFiles: 3001)),
        ]
        for page in 1...30 {
            let first = (page - 1) * 100
            let files = (first..<(first + 100)).map { index in
                #"{"filename":"file-\#(index)","status":"modified","additions":1,"deletions":1}"#
            }
            replies.append(.init(path: "pulls/7/files", page: page, json: "[\(files.joined(separator: ","))]", headers:
                page < 30 ? ["Link": "<https://api.github.com/ignored?page=\(page + 1)>; rel=\"next\""] : [:]))
        }
        replies.append(.init(path: "pulls/7/comments", page: 1, json: "[]"))
        replies.append(.init(path: "pulls/7/reviews", page: 1, json: "[]"))
        replies.append(.init(path: "pulls/7", json: pull(changedFiles: 3001)))

        let snapshot = try await GitHubReviewFixture(replies).client.snapshot(in: project, number: 7)

        #expect(snapshot.files.count == 3000)
        #expect(snapshot.filesIncomplete)
    }

    @Test func loadsReplyLocationsFromTheRootAcrossPages() async throws {
        let reply = #"{"id":24,"body":"Reply appeared first","path":"new.swift","line":4,"side":"LEFT","commit_id":"\#(baseSHA)","in_reply_to_id":20}"#
        let separate = #"{"id":25,"body":"Another thread on the same row","path":"new.swift","line":5,"side":"LEFT","commit_id":"\#(headSHA)"}"#
        let secondReply = #"{"id":28,"body":"Another reply","path":"new.swift","commit_id":"\#(headSHA)","in_reply_to_id":20}"#
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: reviewer),
            .init(path: "pulls/7", json: pull(changedFiles: 1)),
            .init(path: "pulls/7/files", page: 1, json: "[\(file)]"),
            .init(path: "pulls/7/comments", page: 1, json: "[\(reply),\(separate)]", headers: ["Link": nextPage]),
            .init(path: "pulls/7/comments", page: 2, json: "[\(comment),\(secondReply)]"),
            .init(path: "pulls/7/reviews", page: 1, json: "[]"),
            .init(path: "pulls/7", json: pull(changedFiles: 1)),
        ])

        let notes = try await fixture.client.snapshot(in: project, number: 7).discussions

        let anchor = HostedLineAnchor(oldPath: "old.swift", newPath: "new.swift", oldLine: 5, newLine: 5)
        #expect(notes.map(\.id) == ["24", "25", "20", "28"])
        #expect(notes.map(\.threadID) == ["20", "25", "20", "20"])
        #expect(notes.map(\.anchor) == [anchor, anchor, anchor, anchor])
        #expect(notes.allSatisfy { $0.revision == revision && !$0.isOutdated })
    }

    @Test func leavesRepliesWithoutAResolvableRootOffTheDiff() async throws {
        let staleReply = #"{"id":26,"body":"Reply to old revision","path":"new.swift","line":4,"side":"RIGHT","commit_id":"\#(headSHA)","in_reply_to_id":21}"#
        let orphan = #"{"id":27,"body":"Missing root","path":"new.swift","line":4,"side":"RIGHT","commit_id":"\#(headSHA)","in_reply_to_id":99}"#
        let anotherOrphan = #"{"id":28,"body":"Same missing root","path":"new.swift","line":5,"side":"RIGHT","commit_id":"\#(headSHA)","in_reply_to_id":99}"#
        let fileComment = #"{"id":29,"body":"Whole file","path":"new.swift","commit_id":"\#(headSHA)","subject_type":"file"}"#
        let omitted = #"{"id":30,"body":"Missing patch","path":"large.swift","line":1,"side":"RIGHT","commit_id":"\#(headSHA)"}"#
        let general = #"{"id":31,"state":"COMMENTED","body":"Whole request","commit_id":"\#(headSHA)","submitted_at":"2026-11-29T06:00:00Z"}"#
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: reviewer),
            .init(path: "pulls/7", json: pull(changedFiles: 2)),
            .init(path: "pulls/7/files", page: 1, json: "[\(file),\(truncated)]"),
            .init(path: "pulls/7/comments", page: 1,
                  json: "[\(outdatedComment),\(staleReply),\(orphan),\(anotherOrphan),\(fileComment),\(omitted)]"),
            .init(path: "pulls/7/reviews", page: 1, json: "[\(general)]"),
            .init(path: "pulls/7", json: pull(changedFiles: 2)),
        ])

        let notes = try await fixture.client.snapshot(in: project, number: 7).discussions

        #expect(notes.map(\.id) == ["21", "26", "27", "28", "29", "30", "review-31"])
        #expect(notes.map(\.threadID) == ["21", "21", "99", "99", "29", "30", "review-31"])
        #expect(notes.map(\.hasDiffLocation) == [true, true, true, true, true, true, false])
        #expect(notes.allSatisfy { $0.anchor == nil })
        #expect(notes.map(\.revision) == [nil, nil, nil, nil, revision, revision, revision])
        #expect(notes.map(\.isOutdated) == [true, true, false, false, false, false, false])
    }

    @Test func includesSubmittedReviewSummariesFromEveryPageAlongsideInlineComments() async throws {
        let pending = #"{"id":22,"state":"PENDING","body":"Private draft"}"#
        let whitespace = #"{"id":23,"state":"APPROVED","body":" \n","submitted_at":"2026-11-29T06:00:00Z"}"#
        let current = #"{"id":20,"state":"APPROVED","body":"Looks good overall","user":{"id":42,"login":"reviewer"},"commit_id":"\#(headSHA)","submitted_at":"2026-11-29T06:00:00Z"}"#
        let earlier = #"{"id":24,"state":"CHANGES_REQUESTED","body":"Earlier review","commit_id":"\#(baseSHA)","submitted_at":"2026-11-27T06:00:00Z"}"#
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: reviewer),
            .init(path: "pulls/7", json: pull()),
            .init(path: "pulls/7/files", page: 1, json: "[\(file)]"),
            .init(path: "pulls/7/comments", page: 1, json: "[\(comment)]"),
            .init(path: "pulls/7/reviews", page: 1, json: "[\(current),\(pending),\(whitespace)]", headers: ["Link": nextPage]),
            .init(path: "pulls/7/reviews", page: 2, json: "[\(earlier)]"),
            .init(path: "pulls/7", json: pull()),
        ])

        let snapshot = try await fixture.client.snapshot(in: project, number: 7)

        #expect(snapshot.discussions.map(\.id) == ["20", "review-20", "review-24"])
        let summary = try #require(snapshot.discussions.first { $0.id == "review-20" })
        #expect(summary.body == "Looks good overall")
        #expect(summary.author == "reviewer")
        #expect(summary.anchor == nil)
        #expect(summary.revision == revision)
        #expect(!summary.isOutdated)
        #expect(snapshot.discussions.last?.isOutdated == true)
    }

    @Test func refusesASnapshotWhenTheTargetMovesDuringCollection() async throws {
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: reviewer),
            .init(path: "pulls/7", json: pull()),
            .init(path: "pulls/7/files", page: 1, json: "[\(file)]"),
            .init(path: "pulls/7/comments", page: 1, json: "[]"),
            .init(path: "pulls/7/reviews", page: 1, json: "[]"),
            .init(path: "pulls/7", json: pull(base: String(repeating: "2", count: 40))),
        ])

        await #expect(throws: HostedReviewError.revisionChanged) {
            try await fixture.client.snapshot(in: project, number: 7)
        }
    }

    @Test func submitsOneForkReviewPinnedToHeadWithBothSidesOfARename() async throws {
        let fixture = GitHubReviewFixture(submissionReplies(writeJSON: reviewResponse(state: "CHANGES_REQUESTED")))
        let inlineComment = """
            Use `parse(cafe\u{0301})` here.

            ````swift
                let fence = "```"

                return fence
            ````
            """
        let summary = "**Please revise** the *fallback* in `parse(cafe\u{0301})`.\n"
        let markdownDraft = HostedDraft(id: rightDraft.id, body: inlineComment,
                                        anchor: rightDraft.anchor, revision: revision)

        let result = try await fixture.client.submit(in: project, number: 7, revision: revision,
            drafts: [leftDraft, markdownDraft], summary: summary, verdict: .requestChanges)

        #expect(result.feedbackPublished)
        #expect(result.verdictApplied)
        let writes = await fixture.requests.filter { $0.method == "POST" }
        #expect(writes.map(\.path) == ["repos/upstream/project/pulls/7/reviews"])
        let rawBody = try #require(writes.first?.body)
        let body = try #require(JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
        #expect(body["commit_id"] as? String == headSHA)
        #expect(body["event"] as? String == "REQUEST_CHANGES")
        let postedSummary = try #require(body["body"] as? String)
        #expect(postedSummary.utf8.elementsEqual(summary.utf8))
        let comments = try #require(body["comments"] as? [[String: Any]])
        #expect(comments.map { $0["path"] as? String } == ["new.swift", "new.swift"])
        #expect(comments.map { $0["side"] as? String } == ["LEFT", "RIGHT"])
        #expect(comments.map { $0["line"] as? Int } == [4, 4])
        let postedComments = try comments.map { try #require($0["body"] as? String) }
        #expect(postedComments.map { Data($0.utf8) } == [Data(leftDraft.body.utf8), Data(inlineComment.utf8)])
    }

    @Test func acceptsAnApprovalWithoutASummaryAndChecksTheReturnedVerdict() async throws {
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: reviewer), .init(path: "pulls/7", json: pull()),
            .init(method: "POST", path: "pulls/7/reviews", json: reviewResponse(state: "APPROVED")),
        ])

        let result = try await fixture.client.submit(in: project, number: 7, revision: revision,
            drafts: [], summary: "", verdict: .approve)

        #expect(result.verdictApplied)
        #expect(!result.feedbackPublished)
        let body = try #require(await fixture.requests.last?.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["event"] as? String == "APPROVE")
        #expect(json["body"] == nil)
    }

    @Test(arguments: [HostedVerdict.comment, .requestChanges])
    func requiresASummaryForCommentAndRequestChanges(verdict: HostedVerdict) async {
        let fixture = GitHubReviewFixture([])

        await #expect(throws: HostedReviewError.unavailable) {
            try await fixture.client.submit(in: project, number: 7, revision: revision,
                drafts: [rightDraft], summary: "  \n", verdict: verdict)
        }
        #expect(await fixture.requests.isEmpty)
    }

    @Test func refusesSubmissionWhenTheHeadMovesAfterCheckingAnchors() async {
        let fixture = GitHubReviewFixture(Array(submissionReplies().dropLast(2)) + [
            .init(path: "pulls/7", json: pull(head: String(repeating: "3", count: 40))),
        ])

        await #expect(throws: HostedReviewError.revisionChanged) {
            try await fixture.client.submit(in: project, number: 7, revision: revision,
                drafts: [rightDraft], summary: "", verdict: .approve)
        }
        #expect(await !fixture.requests.contains { $0.method == "POST" })
    }

    @Test func refusesAnAnchorOutsideTheCurrentPatch() async {
        let fixture = GitHubReviewFixture(Array(submissionReplies().dropLast()))
        let draft = HostedDraft(id: "misplaced", body: "Check here", anchor: HostedLineAnchor(
            oldPath: "old.swift", newPath: "new.swift", oldLine: nil, newLine: 8), revision: revision)

        await #expect(throws: HostedReviewError.draftsChanged) {
            try await fixture.client.submit(in: project, number: 7, revision: revision,
                drafts: [draft], summary: "", verdict: .approve)
        }
        #expect(await !fixture.requests.contains { $0.method == "POST" })
    }

    @Test func refusesSelfApprovalBeforeTheWrite() async {
        let fixture = GitHubReviewFixture([
            .init(path: "user", json: #"{"id":17,"login":"PullAuthor"}"#), .init(path: "pulls/7", json: pull()),
        ])

        await #expect(throws: HostedReviewError.permissionDenied) {
            try await fixture.client.submit(in: project, number: 7, revision: revision,
                drafts: [], summary: "", verdict: .approve)
        }
        #expect(await !fixture.requests.contains { $0.method == "POST" })
    }

    @Test func preservesTheSafeValidationStatusForBrowserPendingReviewRecovery() async {
        let fixture = GitHubReviewFixture(submissionReplies(writeJSON: #"{"message":"User can only have one pending review per pull request"}"#, status: 422))

        await #expect(throws: HostedHTTPError.self) {
            do {
                _ = try await fixture.client.submit(in: project, number: 7, revision: revision,
                    drafts: [rightDraft], summary: "See comment", verdict: .comment)
            } catch let error as HostedHTTPError {
                #expect(error.status == 422)
                #expect(!String(describing: error).contains("one pending review"))
                throw error
            }
        }
        #expect(await fixture.requests.filter { $0.method == "POST" }.count == 1)
    }

    @Test(arguments: [200, 503])
    func leavesAnUnconfirmedReviewAmbiguousWithoutRetrying(status: Int) async {
        let fixture = GitHubReviewFixture(submissionReplies(writeJSON: reviewResponse(state: "PENDING"), status: status))

        await #expect(throws: HostedReviewError.ambiguous) {
            try await fixture.client.submit(in: project, number: 7, revision: revision,
                drafts: [rightDraft], summary: "See comment", verdict: .comment)
        }
        #expect(await fixture.requests.filter { $0.method == "POST" }.count == 1)
    }

    private var project: HostedProject {
        HostedProject(provider: .gitHub, baseURL: URL(string: "https://github.com")!, path: "upstream/project")
    }

    private var revision: HostedRevision { HostedRevision(base: baseSHA, head: headSHA, start: nil) }
    private var baseSHA: String { String(repeating: "a", count: 40) }
    private var headSHA: String { String(repeating: "b", count: 40) }
    private let reviewer = #"{"id":42,"login":"reviewer"}"#
    private let nextPage = #"<https://api.github.com/repositories/12/pulls/7/files?page=2>; rel="next""#
    private let file = #"{"filename":"new.swift","previous_filename":"old.swift","status":"renamed","additions":1,"deletions":1,"patch":"@@ -4,2 +4,2 @@\n-previous\n+replacement\n same"}"#
    private let binary = #"{"filename":"binary.png","status":"added","additions":0,"deletions":0}"#
    private let truncated = #"{"filename":"large.swift","status":"modified","additions":2,"deletions":0,"patch":"@@ -1 +1,2 @@\n old\n+only first hunk"}"#

    private var comment: String {
        #"{"id":20,"user":{"id":11,"login":"someone"},"body":"Check this context","path":"new.swift","line":5,"side":"RIGHT","commit_id":"\#(headSHA)","subject_type":"line"}"#
    }

    private var outdatedComment: String {
        #"{"id":21,"user":null,"body":"From an earlier revision","path":"new.swift","line":null,"original_line":5,"side":"RIGHT","commit_id":"\#(baseSHA)","subject_type":"line"}"#
    }

    private var leftDraft: HostedDraft {
        HostedDraft(id: "left", body: "Removal comment", anchor: HostedLineAnchor(
            oldPath: "old.swift", newPath: "new.swift", oldLine: 4, newLine: nil), revision: revision)
    }

    private var rightDraft: HostedDraft {
        HostedDraft(id: "right", body: "Addition comment", anchor: HostedLineAnchor(
            oldPath: "old.swift", newPath: "new.swift", oldLine: nil, newLine: 4), revision: revision)
    }

    private func pull(number: Int = 7, base: String? = nil, head: String? = nil, changedFiles: Int = 3) -> String {
        #"{"number":\#(number),"title":"Review this fork","user":{"id":17,"login":"PullAuthor"},"state":"open","draft":false,"changed_files":\#(changedFiles),"base":{"sha":"\#(base ?? baseSHA)","ref":"main","repo":{"full_name":"upstream/project"}},"head":{"sha":"\#(head ?? headSHA)","ref":"from-fork","repo":{"full_name":"PullAuthor/project"}}}"#
    }

    private func reviewResponse(state: String) -> String {
        #"{"id":100,"state":"\#(state)","commit_id":"\#(headSHA)","submitted_at":"2026-11-29T06:00:00Z"}"#
    }

    private func submissionReplies(writeJSON: String = "{}", status: Int = 200) -> [GitHubReviewFixture.Reply] {
        [
            .init(path: "user", json: reviewer),
            .init(path: "pulls/7", json: pull()),
            .init(path: "pulls/7/files", page: 1, json: "[\(file)]"),
            .init(path: "pulls/7", json: pull()),
            .init(method: "POST", path: "pulls/7/reviews", json: writeJSON, status: status),
        ]
    }
}

private actor GitHubReviewFixture {
    struct Reply: Sendable {
        var method = "GET"
        let path: String
        var page: Int? = nil
        let json: String
        var headers: [String: String] = [:]
        var status = 200
        var cancelled = false
    }

    struct Request: Sendable {
        let method: String
        let path: String
        let query: [URLQueryItem]
        let body: Data?
    }

    private enum Error: Swift.Error { case unexpectedRequest }
    private let replies: [Reply]
    private(set) var requests: [Request] = []

    init(_ replies: [Reply]) {
        self.replies = replies
    }

    nonisolated var client: GitHubReviewClient {
        GitHubReviewClient(http: HostedHTTPClient { method, path, query, body in
            try await self.send(method: method, path: path.joined(separator: "/"), query: query, body: body)
        })
    }

    private func send(method: String, path: String, query: [URLQueryItem], body: Data?) throws -> HostedHTTPResponse {
        defer { requests.append(Request(method: method, path: path, query: query, body: body)) }
        guard let reply = replies.dropFirst(requests.count).first else { throw Error.unexpectedRequest }
        let expectedPath = ["user", "graphql"].contains(reply.path) ? reply.path : "repos/upstream/project/\(reply.path)"
        guard reply.method == method, expectedPath == path,
              reply.page.map(String.init) == query.first(where: { $0.name == "page" })?.value else {
            Issue.record("Unexpected GitHub fixture request \(method) \(path)")
            throw Error.unexpectedRequest
        }
        if reply.cancelled { throw CancellationError() }
        return HostedHTTPResponse(data: Data(reply.json.utf8), headers: reply.headers, status: reply.status)
    }
}
