import Foundation
import GitCore
import Testing

@testable import Gitter

@MainActor
struct HostedReviewSessionTests {
    private let scratch = SessionScratchDirectory()
    @Test func cancelAndSwitchDiscardsLateSnapshot() async throws {
        let client = SessionReviewClient()
        let block = SessionReadBlock()
        await client.hold(number: 1, at: block)
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        let oldRead = try #require(session.readTask)
        await block.waitUntilStarted()
        session.selectRequest(2)
        await session.readTask?.value
        #expect(session.snapshot?.request.number == 2)
        await block.release()
        await oldRead.value
        #expect(session.snapshot?.request.number == 2)
        #expect(!session.isReading)
    }

    @Test func pastedRequestRecoversCancelledOpenRequestList() async throws {
        let client = SessionReviewClient()
        let block = SessionReadBlock()
        await client.holdFirstRoster(at: block)
        let session = try makeSession(client: client)
        let oldRead = try #require(session.readTask)
        await block.waitUntilStarted()
        session.openRequest(url: "https://github.com/org/repo/pull/2")
        await session.readTask?.value
        await block.release()
        await oldRead.value
        #expect(session.snapshot?.request.number == 2)
        #expect(session.requests.map(\.number) == [1, 2])
    }

    @Test func selectsByteDistinctPathsAndReanchorsStaleDraftExplicitly() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.selectPath(Data("e\u{301}.swift".utf8))
        let file = try #require(session.selectedFile)
        #expect(Array(file.displayPath.utf8) == [101, 204, 129, 46, 115, 119, 105, 102, 116])
        let line = try #require(file.parsedDiff?.hunks.first?.lines.last)
        let anchor = try #require(session.anchor(for: line))
        #expect(await session.saveDraft(body: "local draft", anchor: anchor))
        let earlier = try #require(session.drafts.first)
        session.summary = "review"

        await client.advance()
        session.refresh()
        await session.readTask?.value
        #expect(session.selectedPath == Data("e\u{301}.swift".utf8))
        #expect(!session.canPrepareSubmission)
        #expect(session.drafts.first?.revision?.head == "first")
        #expect(await session.saveDraft(body: earlier.body, anchor: anchor, editing: earlier))
        #expect(session.drafts.first?.revision?.head == "second")
        #expect(session.canPrepareSubmission)
    }

    @Test func gitLabServerPathAliasesKeepAddedAndDeletedAnchorsCurrent() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        let revision = HostedRevision(base: "base", head: "first", start: "start")
        let added = HostedDraft(id: "17", body: "an added line",
            anchor: HostedLineAnchor(oldPath: "Added.swift", newPath: "Added.swift", oldLine: nil, newLine: 1),
            revision: revision)
        let deleted = HostedDraft(id: "18", body: "a deleted line",
            anchor: HostedLineAnchor(oldPath: "Deleted.swift", newPath: "Deleted.swift", oldLine: 1, newLine: nil),
            revision: revision)
        await client.setPending([added, deleted])
        let session = try makeSession(client: client, provider: .gitLab)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        #expect(session.canKeepDraftAnchor(added))
        #expect(session.canKeepDraftAnchor(deleted))
        #expect(session.canPrepareSubmission)
        session.prepareSubmission()
        #expect(session.confirmation?.drafts == [added, deleted])
    }

    @Test func browserOnlyPendingDraftDisablesBatchAndEditing() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        let note = HostedDraft(id: "22", body: "", anchor: nil, revision: nil, requiresBrowser: true)
        await client.setPending([note])
        let session = try makeSession(client: client, provider: .gitLab)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.summary = "proposed feedback"
        #expect(!session.canPrepareSubmission)
        #expect(!session.canKeepDraftAnchor(note))
        #expect(!(await session.saveDraft(body: "rewritten", anchor: nil, editing: note)))
        #expect(!(await session.deleteDraft(note)))
        #expect(session.issue == .review(.unsupported))
    }

    @Test func expiredConfirmationInAnotherWindowLeavesChangedDraftsUnsent() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
        }
        first.summary = "agreed first summary"
        first.prepareSubmission()
        let confirmed = try #require(first.confirmation)
        second.refresh()
        await second.readTask?.value
        second.summary = "changed in another window"

        await first.confirmSubmission()?.value

        #expect(confirmed.summary == "agreed first summary")
        #expect(await client.submissions.isEmpty)
        #expect(first.issue == .review(.draftsChanged))
        #expect(second.summary == "changed in another window")
    }

    @Test func staleSummaryEditPreservesNewerText() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
        }
        first.summary = "newer text"
        second.summary = "a stale editor change"
        #expect(second.issue == .review(.draftsChanged))
        #expect(second.summary == "newer text")
        first.refresh()
        await first.readTask?.value
        #expect(first.summary == "newer text")
    }

    @Test func ambiguousReviewPreservesTextAndRequiresFreshReadBeforeRetry() async throws {
        let client = SessionReviewClient()
        await client.failSubmission(.ambiguous)
        let services = makeServices(client: client)
        let original = try makeSession(client: client, services: services)
        await original.readTask?.value
        original.selectRequest(1)
        await original.readTask?.value
        original.summary = "Keep this text"
        original.prepareSubmission()
        await original.confirmSubmission()?.value

        #expect(original.needsReconciliation)
        #expect(!original.reconciled)
        #expect(!original.canPrepareSubmission)

        let reopened = try makeSession(client: client, services: services)
        await reopened.readTask?.value
        reopened.selectRequest(1)
        await reopened.readTask?.value
        #expect(reopened.summary == "Keep this text")
        #expect(reopened.reconciled)
        #expect(!reopened.canPrepareSubmission)
        reopened.acknowledgeReconciliation()
        #expect(reopened.canPrepareSubmission)
        #expect(await client.submissions.count == 1)
    }

    @Test func uncertainGitLabFeedbackKeepsSummaryAndDisablesRetry() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        await client.setUncertainPublication()
        let note = HostedDraft(id: "19", body: "Recover this exact draft", anchor: nil, revision: nil)
        await client.setPending([note])
        let session = try makeSession(client: client, provider: .gitLab)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.summary = "Check remote feedback before retry"
        session.prepareSubmission()
        await session.confirmSubmission()?.value

        #expect(session.submission?.feedbackPublished == true)
        #expect(session.needsReconciliation)
        #expect(!session.reconciled)
        #expect(!session.canPrepareSubmission)
        #expect(!session.canRetryApproval)
        #expect(session.summary == "Check remote feedback before retry")
        #expect(session.drafts.isEmpty)
        #expect(session.recoveryDrafts == [note])

        session.refresh()
        await session.readTask?.value
        session.acknowledgeReconciliation()
        #expect(session.recoveryDrafts == [note])
        session.prepareSubmission()
        #expect(session.confirmation?.drafts.isEmpty == true)
        session.cancelSubmission()
        session.clearRecoveryDrafts()
        #expect(session.recoveryDrafts.isEmpty)
    }

    @Test func partialGitLabApprovalRetriesWithoutRepublishing() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        await client.setPartialApproval()
        let services = makeServices(client: client, provider: .gitLab)
        let session = try makeSession(client: client, provider: .gitLab, services: services)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.summary = "Send once"
        session.verdict = .approve
        session.prepareSubmission()
        await session.confirmSubmission()?.value

        #expect(session.submission?.feedbackPublished == true)
        #expect(session.submission?.verdictApplied == false)
        #expect(session.summary.isEmpty)
        #expect(session.canRetryApproval)
        let reopened = try makeSession(client: client, provider: .gitLab, services: services)
        await reopened.readTask?.value
        reopened.selectRequest(1)
        await reopened.readTask?.value
        #expect(reopened.submission == nil)
        #expect(reopened.canRetryApproval)
        reopened.prepareSubmission(approvalOnly: true)
        await reopened.confirmSubmission()?.value
        let calls = await client.submissions
        #expect(calls.map(\.summary) == ["Send once", ""])
        #expect(calls.map(\.drafts) == [[], []])
        #expect(calls.map(\.verdict) == [.approve, .approve])
        #expect(reopened.submission?.verdictApplied == true)
        #expect(!reopened.canRetryApproval)
    }

    @Test func providerWriteOutcomeRemainsVisibleWhenReloadFails() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.verdict = .approve
        session.prepareSubmission()
        await client.failNextSnapshot()
        await session.confirmSubmission()?.value

        #expect(session.submission?.verdictApplied == true)
        #expect(session.snapshot?.request.number == 1)
        #expect(session.issue == .review(.transport))
        #expect(!session.canEdit)

        session.refresh()
        await session.readTask?.value
        #expect(session.canEdit)
    }

    @Test func completedApprovalInvalidatesAnotherWindowsEmptyConfirmation() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            session.verdict = .approve
            session.prepareSubmission()
        }
        await first.confirmSubmission()?.value
        #expect(first.submission?.verdictApplied == true)
        await second.confirmSubmission()?.value
        #expect(second.issue == .review(.draftsChanged))
        #expect(await client.submissions.count == 1)
    }

    @Test func concurrentWindowsRefuseSecondWriteForSameReview() async throws {
        let client = SessionReviewClient()
        let block = SessionReadBlock()
        await client.holdSubmission(at: block)
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            session.verdict = .approve
            session.prepareSubmission()
        }
        let write = try #require(first.confirmSubmission())
        await block.waitUntilStarted()
        #expect(first.isWriting)
        await second.confirmSubmission()?.value
        #expect(second.issue == .busy)
        await block.release()
        await write.value
        #expect(await client.submissions.count == 1)
    }

    #if !SWIFT_PACKAGE
        @Test(.leavesTheRealDefaultsAlone) func windowAndRepositoryReplacementWaitForHostedWriteOutcome() async throws {
            let (store, _, cleanup) = makeTestStore()
            defer { cleanup() }
            let client = SessionReviewClient()
            let block = SessionReadBlock()
            await client.holdSubmission(at: block)
            let session = try makeSession(client: client)
            store.hostedReview = session
            session.isDraftEditorOpen = true
            store.leaveHostedReview()
            store.openInPlace(scratch.url)
            store.close()
            #expect(store.hostedReview === session)
            #expect(!store.isClosed)
            #expect(session.issue == .draftEditorOpen)
            session.isDraftEditorOpen = false
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            session.verdict = .approve
            session.prepareSubmission()
            let write = try #require(session.confirmSubmission())
            await block.waitUntilStarted()

            store.leaveHostedReview()
            store.openInPlace(scratch.url)
            store.close()
            #expect(store.hostedReview === session)
            #expect(!store.isClosed)
            #expect(session.issue == .busy)

            await block.release()
            await write.value
            #expect(session.submission?.verdictApplied == true)
            store.close()
            #expect(store.isClosed)
            #expect(store.hostedReview == nil)
        }
    #endif

    private func makeServices(client: SessionReviewClient, provider: HostedProvider = .gitHub) -> HostedReviewServices {
        let base = provider == .gitHub ? HostedRemote.gitHubBase : HostedRemote.gitLabBase
        let account = HostedConnection(provider: provider, baseURL: base, identity: SessionReviewClient.account)
        return HostedReviewServices(connections: { [account] }, makeClient: { _ in client },
                                    drafts: HostedDraftStore(directory: scratch.url))
    }

    private func makeSession(
        client: SessionReviewClient, provider: HostedProvider = .gitHub, services: HostedReviewServices? = nil
    ) throws -> HostedReviewSession {
        let host = provider == .gitHub ? "github.com" : "gitlab.com"
        let session = HostedReviewSession(
            remotes: [Remote(name: "origin", fetchURL: "https://\(host)/org/repo.git", pushURL: nil)],
            services: services ?? makeServices(client: client, provider: provider))
        session.selectProject(try #require(session.projects.first))
        return session
    }
}

private final class SessionScratchDirectory {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    deinit { try? FileManager.default.removeItem(at: url) }
}

private actor SessionReadBlock {
    private var started = false
    private var open = false
    private var waitingForStart: CheckedContinuation<Void, Never>?
    private var waitingForRelease: CheckedContinuation<Void, Never>?

    func hold() async {
        started = true
        waitingForStart?.resume()
        if !open { await withCheckedContinuation { waitingForRelease = $0 } }
    }

    func waitUntilStarted() async {
        if !started { await withCheckedContinuation { waitingForStart = $0 } }
    }

    func release() {
        open = true
        waitingForRelease?.resume()
    }
}

private actor SessionReviewClient: HostedReviewClient {
    struct Submission: Sendable {
        let drafts: [HostedDraft]
        let summary: String
        let verdict: HostedVerdict
    }

    static let account = HostedIdentity(id: "1", username: "reviewer")
    private let provider: HostedProvider
    private var head = "first"
    private var blockedNumber: Int?
    private var readBlock: SessionReadBlock?
    private var rosterBlock: SessionReadBlock?
    private var writeBlock: SessionReadBlock?
    private var submissionError: HostedReviewError?
    private var partialApproval = false
    private var uncertainPublication = false
    private var nextSnapshotFails = false
    private var pending: [HostedDraft] = []
    private(set) var submissions: [Submission] = []

    init(provider: HostedProvider = .gitHub) { self.provider = provider }
    func advance() { head = "second" }
    func hold(number: Int, at block: SessionReadBlock) { blockedNumber = number; readBlock = block }
    func holdFirstRoster(at block: SessionReadBlock) { rosterBlock = block }
    func holdSubmission(at block: SessionReadBlock) { writeBlock = block }
    func failSubmission(_ error: HostedReviewError) { submissionError = error }
    func setPartialApproval() { partialApproval = true }
    func setUncertainPublication() { uncertainPublication = true }
    func failNextSnapshot() { nextSnapshotFails = true }
    func setPending(_ drafts: [HostedDraft]) { pending = drafts }

    func identity() async throws -> HostedIdentity { Self.account }

    func pendingDrafts(in project: HostedProject, number: Int) async throws -> [HostedDraft] { pending }

    func openRequests(in project: HostedProject) async throws -> [HostedRequest] {
        if let rosterBlock {
            self.rosterBlock = nil
            await rosterBlock.hold()
        }
        return [request(1, in: project), request(2, in: project)]
    }

    func snapshot(in project: HostedProject, number: Int) async throws -> HostedReviewSnapshot {
        if number == blockedNumber { await readBlock?.hold() }
        if nextSnapshotFails {
            nextSnapshotFails = false
            throw HostedReviewError.transport
        }
        return HostedReviewSnapshot(request: request(number, in: project),
            revision: HostedRevision(base: "base", head: head, start: provider == .gitLab ? "start" : nil),
            files: ["é.swift", "e\u{301}.swift"].map {
                HostedFile(oldPath: $0, newPath: $0, kind: .modified, patch: "@@ -1 +1 @@\n-old\n+new")
            } + [
                HostedFile(oldPath: nil, newPath: "Added.swift", kind: .added, patch: "@@ -0,0 +1 @@\n+new"),
                HostedFile(oldPath: "Deleted.swift", newPath: nil, kind: .deleted, patch: "@@ -1 +0,0 @@\n-old")
            ], discussions: [], verdicts: [.comment, .approve], filesIncomplete: false)
    }

    func submit(in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft],
                summary: String, verdict: HostedVerdict) async throws -> HostedSubmission {
        submissions.append(Submission(drafts: drafts, summary: summary, verdict: verdict))
        await writeBlock?.hold()
        if let submissionError { throw submissionError }
        if uncertainPublication {
            pending = []
            return HostedSubmission(feedbackPublished: true, verdictApplied: false, requiresReconciliation: true)
        }
        if partialApproval {
            partialApproval = false
            return HostedSubmission(feedbackPublished: true, verdictApplied: false, canRetryApproval: true)
        }
        return HostedSubmission(feedbackPublished: !summary.isEmpty, verdictApplied: true)
    }

    private func request(_ number: Int, in project: HostedProject) -> HostedRequest {
        HostedRequest(number: number, title: "Review \(number)", author: "author", sourceBranch: "feature",
                      targetBranch: "main", isDraft: false, isOpen: true, webURL: project.baseURL)
    }
}
