#if DEBUG
import Foundation

/// Shared by the guarded debug launch and hosted view tests. The client never opens a connection.
actor DebugHostedReviewFixture: HostedReviewClient {
    static let baseURL = URL(string: "https://gitlab.review.invalid")!
    static let project = HostedProject(provider: .gitLab, baseURL: baseURL, path: "platform/router")
    static let remote = baseURL.absoluteString + "/platform/router.git"
    static let account = HostedIdentity(id: "246", username: "Maya Chen")
    static let connection = HostedConnection(provider: .gitLab, baseURL: baseURL, identity: account)
    static let requestNumber = 2461
    static let policy = "services/review/rules/policy.swift"

    enum Mutation: Equatable {
        case thread(HostedThreadTarget.ID, HostedThreadOperation)
        case save(HostedDraft)
        case delete(HostedDraft)
        case submit(revision: HostedRevision, drafts: [HostedDraft], summary: String, verdict: HostedVerdict)
    }

    private static let initial = HostedRevision(base: "5a1a1f2" + String(repeating: "1", count: 33),
        head: "49cbe18" + String(repeating: "2", count: 33), start: "61eab07" + String(repeating: "3", count: 33))
    private static let advanced = HostedRevision(base: initial.base,
        head: "b70c3a9" + String(repeating: "4", count: 33), start: initial.start)
    private static let previous = HostedRevision(base: initial.base,
        head: "f198adc" + String(repeating: "5", count: 33), start: initial.start)
    private static let request = HostedRequest(number: requestNumber, title: "Harden route policy",
        author: "Maya Chen", sourceBranch: "route-policy", targetBranch: "main", isDraft: false, isOpen: true,
        webURL: baseURL.appending(path: "platform/router/-/merge_requests/2461"))
    private static let otherRequest = HostedRequest(number: 2462, title: "Separate review",
        author: "Noor Malik", sourceBranch: "different-change", targetBranch: "main", isDraft: false, isOpen: true,
        webURL: baseURL.appending(path: "platform/router/-/merge_requests/2462"))

    private static let files: [HostedFile] = [
        modified(policy), modified("services/router/rules/policy.swift"),
        HostedFile(oldPath: "services/router/rules/old-route.swift", newPath: "services/router/rules/route.swift",
            kind: .renamed, patch: patch),
        HostedFile(oldPath: "services/router/generated/rules.swift", newPath: "services/router/generated/rules.swift",
            kind: .modified, patch: nil, omission: "GitLab omitted this generated diff.")
    ] + (1...146).map { modified("services/router/components/\($0)/policy.swift") }

    private static let patch = "@@ -60,44 +60,44 @@\n" + (60...103).map { line in
        if line == 78 { return "-    allowLegacyRoute()\n+    enforceSourcePolicy()" }
        if line == 94 { return "-    return .allow\n+    return .requireReview" }
        return "     // Route policy rule \(line)"
    }.joined(separator: "\n")

    private static func modified(_ path: String) -> HostedFile {
        HostedFile(oldPath: path, newPath: path, kind: .modified, patch: patch)
    }

    private static func anchor(_ path: String, line: Int = 78) -> HostedLineAnchor {
        HostedLineAnchor(oldPath: path, newPath: path, oldLine: nil, newLine: line)
    }

    private var revision = initial
    private var resolved: [Int: Bool] = [3: true]
    private var replies: [Int: [String]] = [:]
    private let otherRequestDraft: HostedDraft?
    private let submissionResult: HostedSubmission?
    private var failFirstPendingReadAfterWrite: Bool
    private var nextDraftID = 5
    private var remoteDrafts = [
        HostedDraft(id: "1", body: "Can we add coverage for an inherited route?", anchor: anchor(policy), revision: initial),
        HostedDraft(id: "2", body: "Please describe the new default.", anchor: anchor(policy, line: 94), revision: initial),
        HostedDraft(id: "3", body: "Check the legacy route migration.", anchor: anchor("services/router/rules/policy.swift"), revision: initial),
        HostedDraft(id: "4", body: "Please update the rollout notes.", anchor: nil, revision: nil)
    ]
    private(set) var mutations: [Mutation] = []

    init(otherRequestDraft: HostedDraft? = nil, submissionResult: HostedSubmission? = nil,
         failFirstPendingReadAfterWrite: Bool = false) {
        self.failFirstPendingReadAfterWrite = failFirstPendingReadAfterWrite
        self.otherRequestDraft = otherRequestDraft
        self.submissionResult = submissionResult
    }

    @MainActor
    func services(in directory: URL) -> HostedReviewServices {
        HostedReviewServices(connections: { [Self.connection] }, makeClient: { connection in
            guard connection == Self.connection else { throw HostedReviewError.credentials }
            return self
        }, drafts: HostedDraftStore(directory: directory))
    }

    func advanceRevision() { revision = Self.advanced }

    func identity() async throws -> HostedIdentity { Self.account }

    func openRequests(in project: HostedProject) async throws -> [HostedRequest] {
        try check(project, Self.requestNumber)
        return otherRequestDraft == nil ? [Self.request] : [Self.request, Self.otherRequest]
    }

    func snapshot(in project: HostedProject, number: Int) async throws -> HostedReviewSnapshot {
        if project == Self.project, number == Self.otherRequest.number, otherRequestDraft != nil {
            return HostedReviewSnapshot(request: Self.otherRequest, revision: Self.initial, files: [],
                discussions: [], verdicts: [.comment], filesIncomplete: false)
        }
        try check(project, number)
        var discussions: [HostedDiscussion] = []
        var actions: [String: HostedThreadActions] = [:]
        for index in 1...23 {
            let id = String(index)
            let path = index <= 3 ? Self.policy : Self.files[index].displayPath
            let anchor: HostedLineAnchor? = switch index {
            case 21: Self.anchor(Self.policy)
            case 22: Self.anchor("services/router/removed/policy.swift")
            case 23: nil
            default: Self.anchor(path, line: index == 3 ? 94 : 78)
            }
            let body = switch index {
            case 1: "Should this also cover forwarded routes?"
            case 2: "Can we preserve the rejection reason?"
            case 21: "Older feedback about the source policy."
            case 22: "The file for this discussion is missing."
            case 23: """
                Coordinate the rollout with @platform.

                ### Follow up

                - **Correctness**: Check `services/router/policy.swift` before widening the rollout.
                - Keep the recovery test from `abc1234`.

                ### Notes

                *Automated review for @platform.*
                """
            default: "Please check this route rule."
            }
            discussions.append(HostedDiscussion(id: id, author: index.isMultiple(of: 2) ? "Noor Malik" : "Eli Park",
                body: body, anchor: anchor, revision: index == 21 ? Self.previous : (anchor == nil ? nil : revision),
                isOutdated: index == 21))
            discussions += (replies[index] ?? []).enumerated().map { reply, text in
                HostedDiscussion(id: "\(id)-reply-\(reply)", author: Self.account.username, body: text,
                    anchor: anchor, revision: nil, isOutdated: index == 21, threadID: id)
            }
            let isResolved = resolved[index] ?? false
            let resolution = index == 2 ? nil : HostedThreadActions.Resolution(gitHubThreadID: nil,
                isResolved: isResolved, canResolve: !isResolved, canReopen: isResolved, gitLabResolvableNoteIDs: [index])
            actions[id] = HostedThreadActions(target: .init(project: project, number: number,
                id: .gitLab(discussionID: id, rootNoteID: index)), resolution: resolution)
        }
        return HostedReviewSnapshot(request: Self.request, revision: revision, files: Self.files,
            discussions: discussions, verdicts: submissionResult == nil ? [.comment] : [.comment, .requestChanges], filesIncomplete: false, threadActions: actions)
    }

    func pendingDrafts(in project: HostedProject, number: Int) async throws -> [HostedDraft] {
        if project == Self.project, number == Self.otherRequest.number, let otherRequestDraft {
            return [otherRequestDraft]
        }
        try check(project, number)
        if failFirstPendingReadAfterWrite, !mutations.isEmpty {
            failFirstPendingReadAfterWrite = false
            throw HostedReviewError.transport
        }
        return remoteDrafts
    }

    func mutateThread(_ operation: HostedThreadOperation, on actions: HostedThreadActions, accountID: String) async throws {
        try check(actions.target.project, actions.target.number)
        guard accountID == Self.account.id,
              case let .gitLab(id, index) = actions.target.id, id == String(index), (1...23).contains(index) else {
            throw HostedReviewError.threadChanged
        }
        switch operation {
        case .reply(let body): replies[index, default: []].append(body)
        case .setResolved(let desired):
            guard actions.canSetResolved(desired) else { throw HostedReviewError.threadChanged }
            resolved[index] = desired
        }
        mutations.append(.thread(actions.target.id, operation))
    }

    func saveDraft(in project: HostedProject, number: Int, draft: HostedDraft,
                   replacing original: HostedDraft?) async throws -> HostedDraft {
        try check(project, number)
        if draft.anchor != nil, draft.revision != revision { throw HostedReviewError.revisionChanged }
        let saved: HostedDraft
        if let original {
            guard let index = remoteDrafts.firstIndex(of: original) else { throw HostedReviewError.draftsChanged }
            saved = HostedDraft(id: original.id, body: draft.body, anchor: draft.anchor, revision: draft.revision)
            remoteDrafts[index] = saved
        } else {
            saved = HostedDraft(id: String(nextDraftID), body: draft.body, anchor: draft.anchor, revision: draft.revision)
            nextDraftID += 1
            remoteDrafts.append(saved)
        }
        mutations.append(.save(saved))
        return saved
    }

    func deleteDraft(in project: HostedProject, number: Int, draft: HostedDraft) async throws {
        try check(project, number)
        guard let index = remoteDrafts.firstIndex(of: draft) else { throw HostedReviewError.draftsChanged }
        remoteDrafts.remove(at: index)
        mutations.append(.delete(draft))
    }

    func submit(in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft],
                summary: String, verdict: HostedVerdict) async throws -> HostedSubmission {
        try check(project, number)
        guard revision == self.revision else { throw HostedReviewError.revisionChanged }
        guard Set(drafts) == Set(remoteDrafts) else { throw HostedReviewError.draftsChanged }
        guard verdict == .comment || (verdict == .requestChanges && submissionResult != nil) else { throw HostedReviewError.unsupported }
        mutations.append(.submit(revision: revision, drafts: drafts, summary: summary, verdict: verdict))
        if let submissionResult {
            if submissionResult.feedbackPublished, !remoteDrafts.isEmpty { remoteDrafts.removeFirst() }
            return submissionResult
        }
        remoteDrafts.removeAll()
        return HostedSubmission(feedbackPublished: !drafts.isEmpty || !summary.isEmpty, verdictApplied: true)
    }

    private func check(_ project: HostedProject, _ number: Int) throws {
        guard project == Self.project, number == Self.requestNumber else { throw HostedReviewError.unavailable }
    }
}
#endif
