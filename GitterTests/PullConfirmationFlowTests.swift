import Foundation
import GitCore
import Testing

@testable import Gitter

@MainActor @Suite struct PullConfirmationFlowTests {
    private struct IntegrationLog: CommandLog {
        let commands = Recorded<[[String]]>([])
        func record(_ entry: CommandLogEntry) {
            if entry.arguments.first == "merge" || entry.arguments.first == "rebase" {
                commands.update { $0.append(entry.arguments) }
            }
        }
    }

    enum PullDrift: CaseIterable {
        case branch, localTip, remoteTip, detached, upstreamRemoved, upstreamRenamed
    }

    @Test(.timeLimit(.minutes(10)), arguments: [PullMode.merge, .rebase], PullDrift.allCases)
    func confirmedPullRefusesDrift(_ mode: PullMode, _ drift: PullDrift) async throws {
        let (repo, remote) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        try repo.git("restore", "a.txt")
        let log = IntegrationLog()
        let backend = TestBackend(real: CLIGitBackend(commandLog: log))
        let (store, _, fetches, cleanup) = await PullTestFixture.countingStore(repo, backend: backend)
        defer { cleanup() }
        let question = try await PullTestFixture.pullUpToTheSheet(store, fetches: fetches)
        switch drift {
        case .branch:
            try repo.git("switch", "-c", "other")
            try repo.git("branch", "--set-upstream-to=origin/main")
        case .localTip:
            try repo.git("commit", "--amend", "-m", "replacement")
        case .remoteTip:
            let linked = repo.url.deletingLastPathComponent().appending(path: UUID().uuidString)
            try repo.git("worktree", "add", "--detach", linked.path, remote)
            defer { try? FileManager.default.removeItem(at: linked) }
            try repo.git("-C", linked.path, "commit", "--amend", "-m", "replacement")
            try repo.git("-C", linked.path, "update-ref", "refs/remotes/origin/main", "HEAD")
        case .detached:
            try repo.git("switch", "--detach")
        case .upstreamRemoved:
            try repo.git("branch", "--unset-upstream")
        case .upstreamRenamed:
            try repo.git("branch", "local-upstream", remote)
            try repo.git("branch", "--set-upstream-to=local-upstream")
        }
        let head = try repo.git("rev-parse", "HEAD")
        let refs = try repo.git("show-ref")
        let status = try repo.git("status", "--porcelain")
        let index = try repo.git("ls-files", "--stage")
        let contents = try Data(contentsOf: repo.url.appending(path: "a.txt"))
        store.confirmPull(mode, question: question)
        await waitUntilIdle(store)
        let reason: PullReviewError = switch drift {
            case .branch: .branchChanged(reviewed: "main", current: "other")
            case .detached: .branchChanged(reviewed: "main", current: nil)
            case .localTip, .remoteTip: .tipsChanged
            case .upstreamRemoved, .upstreamRenamed: .upstreamChanged
        }
        #expect(store.lastError == RemoteWording.pullReviewFailure(reason))
        #expect(log.commands.value.isEmpty)
        #expect(store.offeredStashAndContinue == nil)
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == nil)
        #expect(try repo.git("rev-parse", "HEAD") == head)
        #expect(try repo.git("show-ref") == refs)
        #expect(try repo.git("status", "--porcelain") == status)
        #expect(try repo.git("ls-files", "--stage") == index)
        #expect(try Data(contentsOf: repo.url.appending(path: "a.txt")) == contents)
    }

    @Test(.timeLimit(.minutes(10)))
    func observedDriftLatchesAndOldButtonsCannotAnswerAFreshPull() async throws {
        let (repo, _) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        try repo.git("restore", "a.txt")
        let log = IntegrationLog()
        let (store, _, fetches, cleanup) = await PullTestFixture.countingStore(repo,
            backend: TestBackend(real: CLIGitBackend(commandLog: log)))
        defer { cleanup() }
        let original = try await PullTestFixture.pullUpToTheSheet(store, fetches: fetches)
        try repo.git("switch", "-c", "sibling")
        try repo.git("branch", "--set-upstream-to=origin/main")
        await store.refresh()
        let reason = PullReviewError.branchChanged(reviewed: "main", current: "sibling")
        #expect(store.pullReviewFailure == reason)
        #expect(RemoteWording.pullReviewFailure(reason) ==
            "You reviewed main. sibling is now checked out. Run Pull again to review the current branch.")
        #expect(store.pullConfirmation == original)
        store.pull()
        await waitUntilIdle(store)
        #expect(store.pullConfirmation == original, "a lane's new question cannot replace an open one")
        try repo.git("switch", "main")
        await store.refresh()
        store.pull()
        await waitUntilIdle(store)
        #expect(store.pullConfirmation == original && store.pullReviewFailure == reason)
        store.confirmPull(.rebase, question: original)
        #expect(store.pullConfirmation == original && !store.isMutating)
        store.activeSheet = nil
        store.pull()
        await waitUntilIdle(store)
        let fresh = try #require(store.pullConfirmation)
        #expect(fresh != original && fresh.review == original.review)
        #expect(store.pullReviewFailure == nil)
        store.confirmPull(.merge, question: original)
        #expect(store.pullConfirmation == fresh && !store.isMutating)
        #expect(log.commands.value.isEmpty)
        try repo.git("branch", "unrelated")
        await store.refresh()
        #expect(store.pullReviewFailure == nil)
        store.confirmPull(.merge, question: fresh)
        await waitUntilIdle(store)
        #expect(log.commands.value.map(\.last) == [original.review.upstream.id])
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == PullMode.merge.rawValue)
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func aDirtyAdmittedPullReportsItsVerificationDuringQuit(_ unreadable: Bool) async throws {
        let (repo, _) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        let wrapper = repo.url.appending(path: ".git/git-check")
        try """
            #!/bin/sh
            if [ "$1" = for-each-ref ] && [ "$5" = refs/remotes/origin/main ] && [ -f .git/fail-verification ]; then exit 128; fi
            exec /usr/bin/git "$@"

            """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        let log = IntegrationLog()
        let backend = TestBackend(real: CLIGitBackend(gitPath: wrapper.path, commandLog: log))
        let (store, _, fetches, cleanup) = await PullTestFixture.countingStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }
        let question = try await PullTestFixture.pullUpToTheSheet(store, fetches: fetches)
        let held = backend.hold(.rebasePull)
        store.confirmPull(.rebase, question: question)
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
        try #require(await waitUntil("the admitted rebase reaches GitCore") { held.waiting })
        if unreadable {
            try repo.write(".git/fail-verification", "fail")
        } else {
            try repo.git("branch", "--unset-upstream")
        }
        held.release()
        await waitUntilIdle(store)
        let outcome = try #require(store.localMutationOutcome(for: id))
        #expect(outcome.disposition == .needsAttention)
        let message = RemoteWording.pullReviewFailure(unreadable ? .unreadable : .upstreamChanged)
        #expect(outcome.resultText == message && store.lastError == message)
        #expect(store.offeredStashAndContinue == nil && store.stashes.isEmpty)
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == nil)
        #expect(log.commands.value.isEmpty)
    }

    @Test(.timeLimit(.minutes(10)))
    func aQuestionPreparedDuringQuitKeepsItsReviewedTips() async throws {
        let (repo, _) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        try repo.git("restore", "a.txt")
        let (store, backend, _, cleanup) = await PullTestFixture.countingStore(repo)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }
        let count = backend.hold(.pullReview)
        store.pull()
        try #require(await waitUntil("Pull is counting the reviewed IDs") { count.waiting })
        store.setLocalQuitPending(true)
        let head = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .newlines)
        try repo.git("commit", "--amend", "-m", "replacement")
        count.release()
        await waitUntilIdle(store)
        let question = try #require(store.pullConfirmation)
        #expect(question.review.branch.id == head)
        store.confirmPull(.merge, question: question)
        #expect(store.pullConfirmation == question)
        await store.refresh()
        store.setLocalQuitPending(false)
        #expect(store.pullReviewFailure == .tipsChanged)
        store.confirmPull(.merge, question: question)
        #expect(!store.isMutating && store.pullConfirmation == question)
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == nil)
    }

    @Test(.timeLimit(.minutes(10)))
    func aRefChangeAfterStashingKeepsTheApplyActionAndStopsTheRetry() async throws {
        let (repo, _) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        let (store, backend, fetches, cleanup) = await PullTestFixture.countingStore(repo)
        defer { cleanup() }
        let question = try await PullTestFixture.pullUpToTheSheet(store, fetches: fetches)
        store.confirmPull(.rebase, question: question)
        await waitUntilIdle(store)
        try #require(store.offeredStashAndContinue?.action == .confirmedPull(question.review, .rebase))
        backend.hook(.stashAll, .after) { try repo.git("branch", "--unset-upstream") }
        store.stashAndContinue()
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
        await waitUntilIdle(store)
        let filed = try #require(store.stashes.first)
        let outcome = try #require(store.localMutationOutcome(for: id))
        #expect(outcome.disposition == .needsAttention)
        #expect(outcome.resultText == RemoteWording.pullReviewFailure(.upstreamChanged))
        #expect(store.stickyNotice?.actions == [.applyStash(filed)])
        #expect(outcome.recoveryNotice == store.stickyNotice)
        #expect(store.headSha == question.review.branch.id)
        #expect(store.activeSheet == nil && fetches.value == 1)
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == nil)
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func divergedAutomaticRetryPreservesRecoveryWhenPreparingItsQuestion(_ failReload: Bool) async throws {
        let (repo, _) = try PullTestFixture.repoBehindOrigin(diverged: false)
        defer { repo.remove() }
        let (store, backend, fetches, cleanup) = await PullTestFixture.countingStore(repo)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }
        store.pull()
        await waitUntilIdle(store)
        try #require(store.offeredStashAndContinue != nil)
        backend.hook(.stashAll, .after) { try repo.commit("b.txt", "new local\n", "diverged") }
        let held = backend.hold(.pullReview)
        if failReload {
            backend.hook(.pullReview, .after) {
                backend.fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: "retry snapshot unavailable"))
            }
        }
        store.stashAndContinue()
        let id = try #require(store.activeLocalMutationID)
        try #require(await waitUntil("the diverged retry is preparing its question") { held.waiting })
        let hidden = HiddenReading(store)
        if failReload { store.setLocalQuitPending(true) }
        held.release()
        await waitUntilIdle(store)
        let saved = try #require(store.stashes.first)
        #expect(store.stickyNotice?.actions == [.applyStash(saved)])
        #expect(fetches.value == 1)
        if failReload {
            #expect(store.pullConfirmation == nil)
            let outcome = try #require(store.localMutationOutcome(for: id))
            #expect(outcome.disposition == .needsAttention && outcome.recoveryNotice == store.stickyNotice)
            #expect(outcome.confirmation == nil)
            let message = try #require(outcome.resultText)
            #expect(message.contains("retry snapshot unavailable") && message.contains("Run Pull again"))
        } else {
            #expect(store.pullConfirmation != nil)
            #expect(HiddenEnding.decide(repository: nil, atHide: hidden, now: HiddenReading(store)) == .alert(LocalQuitWording.confirmation))
        }
    }

    enum OfferObservation: CaseIterable { case detach, gone, unreadable }

    @Test(.timeLimit(.minutes(10)), arguments: OfferObservation.allCases)
    func observationInvalidatesAConfirmedStashOffer(_ change: OfferObservation) async throws {
        let (repo, _) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        let (store, backend, fetches, cleanup) = await PullTestFixture.countingStore(repo)
        defer { cleanup() }
        store.defaults.set(PullMode.merge.rawValue, forKey: RepositoryStore.pullModeKey)
        let question = try await PullTestFixture.pullUpToTheSheet(store, fetches: fetches)
        store.confirmPull(.rebase, question: question)
        await waitUntilIdle(store)
        try #require(store.offeredStashAndContinue != nil)
        switch change {
        case .detach: try repo.git("switch", "--detach")
        case .gone: try repo.git("update-ref", "-d", question.review.upstream.ref)
        case .unreadable: backend.fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: "snapshot unavailable"))
        }
        await store.refresh()
        #expect(store.lastError?.contains("Run Pull again") == true)
        #expect(store.offeredStashAndContinue == nil)
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == PullMode.merge.rawValue)
        #expect(try repo.git("stash", "list").isEmpty)
    }

    @Test(.timeLimit(.minutes(10)))
    func driftInsideStashPreflightKeepsExistingStashAndDirtyBytes() async throws {
        let (repo, _) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        try repo.git("stash", "push", "-m", "existing")
        let stash = try repo.git("rev-parse", "refs/stash")
        try repo.write("a.txt", "unsaved\n")
        let wrapper = repo.url.appending(path: ".git/git-stash-read")
        try """
            #!/bin/sh
            if [ "$*" = 'rev-parse -q --verify refs/stash' ] && [ -f .git/armed ]; then
                /usr/bin/git branch --unset-upstream || exit 1
                /bin/mv .git/armed .git/injected
            fi
            if [ "$1 $2" = 'stash push' ]; then touch .git/stash-started; fi
            exec /usr/bin/git "$@"

            """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        let backend = TestBackend(real: CLIGitBackend(gitPath: wrapper.path))
        let (store, _, fetches, cleanup) = await PullTestFixture.countingStore(repo, backend: backend)
        defer { cleanup() }
        store.defaults.set(PullMode.merge.rawValue, forKey: RepositoryStore.pullModeKey)
        let question = try await PullTestFixture.pullUpToTheSheet(store, fetches: fetches)
        store.confirmPull(.rebase, question: question)
        await waitUntilIdle(store)
        try #require(store.offeredStashAndContinue != nil)
        try repo.write(".git/armed", "yes")
        store.stashAndContinue()
        await waitUntilIdle(store)
        #expect(FileManager.default.fileExists(atPath: repo.url.appending(path: ".git/injected").path))
        #expect(!FileManager.default.fileExists(atPath: repo.url.appending(path: ".git/stash-started").path))
        #expect(store.lastError == RemoteWording.pullReviewFailure(.upstreamChanged))
        #expect(try repo.git("rev-parse", "refs/stash") == stash)
        #expect(try String(contentsOf: repo.url.appending(path: "a.txt"), encoding: .utf8) == "unsaved\n")
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == PullMode.merge.rawValue)
    }

    @Test(.timeLimit(.minutes(10)))
    func ordinaryFastForwardUsesTheFetchedTipWithoutAnAnswer() async throws {
        let (repo, remote) = try PullTestFixture.repoBehindOrigin(diverged: false)
        defer { repo.remove() }
        try repo.git("restore", "a.txt")
        let (store, _, fetches, cleanup) = await PullTestFixture.countingStore(repo)
        defer { cleanup() }
        store.pull()
        await waitUntilIdle(store)
        #expect(store.headSha == remote && fetches.value == 1)
        #expect(store.activeSheet == nil && store.lastError == nil)
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == nil)
    }

    @Test(.timeLimit(.minutes(10)))
    func aLocalUpstreamCanBeReviewedAndRebasedWithoutFetching() async throws {
        let (repo, remote) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        try repo.git("restore", "a.txt")
        try repo.git("branch", "source", remote)
        try repo.git("branch", "--set-upstream-to=source")
        let log = IntegrationLog()
        let (store, _, fetches, cleanup) = await PullTestFixture.countingStore(repo,
            backend: TestBackend(real: CLIGitBackend(commandLog: log)))
        defer { cleanup() }
        store.pull()
        await waitUntilIdle(store)
        let question = try #require(store.pullConfirmation)
        #expect(question.review.upstream == RefTip(ref: "refs/heads/source", id: remote))
        try repo.git("branch", "unrelated")
        await store.refresh()
        store.confirmPull(.rebase, question: question)
        await waitUntilIdle(store)
        #expect(store.lastError == nil && fetches.value == 0)
        #expect(log.commands.value.map(\.last) == [remote])
        #expect(try repo.git("rev-parse", "HEAD^").trimmingCharacters(in: .newlines) == remote)
        #expect(store.defaults.string(forKey: RepositoryStore.pullModeKey) == PullMode.rebase.rawValue)
    }

    @Test(.timeLimit(.minutes(10)))
    func stoppingPullDuringTheReviewReadKeepsTheStoppedOutcome() async throws {
        let (repo, _) = try PullTestFixture.repoBehindOrigin(diverged: true)
        defer { repo.remove() }
        let (store, backend, _, cleanup) = await PullTestFixture.countingStore(repo)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }
        let held = backend.hold(.pullReview)
        backend.hook(.pullReview, .after) { throw PullReviewError.unreadable }
        store.pull()
        try #require(await waitUntil("the review read is held") { held.waiting })
        store.cancelRemoteActivity()
        held.release()
        await waitUntilIdle(store)
        #expect(store.activeSheet == nil && store.lastError == nil)
        #expect(store.notice?.text == RemoteWording.pullStoppedAfterFetch("origin"))
    }
}

/// The remote Pull also used by the Stash and Continue success and refusal controls.
@MainActor enum PullTestFixture {
    /// `main` tracking `origin/main` (a local bare repository), whose new commit changing `a.txt`
    /// has not been fetched yet, and an uncommitted edit of `a.txt`. `diverged`: `main` also has
    /// a commit of its own, on `b.txt`, so the pull asks Merge or Rebase; otherwise it would
    /// fast-forward. Returns the remote commit's sha.
    static func repoBehindOrigin(diverged: Bool) throws -> (ScratchRepo, remoteSha: String) {
        let repo = try ScratchRepo()
        try repo.commit("a.txt", "base\n", "base")
        let bare = try repo.makeBareRemote()
        try repo.git("remote", "add", "origin", bare.path)
        try repo.git("push", "-u", "origin", "main")
        try repo.commit("a.txt", "remote\n", "remote change")
        let sha = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try repo.git("push", "origin", "main")
        try repo.git("reset", "--hard", "HEAD~1")
        // Unfetched: the pull's own fetch is what brings the commit in.
        try repo.git("update-ref", "refs/remotes/origin/main", "HEAD")
        if diverged { try repo.commit("b.txt", "local\n", "local change") }
        try repo.write("a.txt", "local edit\n")
        return (repo, sha)
    }

    /// A store on `repo` through a `TestBackend` whose `fetch` hook counts every fetch (Ruling 2;
    /// `Recorded` is a `Mutex<Int>` that a tuple can carry).
    static func countingStore(_ repo: ScratchRepo, backend: TestBackend = TestBackend()) async
        -> (RepositoryStore, TestBackend, fetches: Recorded<Int>, cleanup: () -> Void)
    {
        let fetches = Recorded(0)
        backend.hook(.fetch) { fetches.update { $0 += 1 } }
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        return (store, backend, fetches, cleanup)
    }

    /// The pull, up to its Merge-or-Rebase sheet: one fetch, and the question about
    /// `origin/main`.
    static func pullUpToTheSheet(
        _ store: RepositoryStore, fetches: Recorded<Int>,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> PullConfirmation {
        store.pull()
        await waitUntilIdle(store)
        let question = try #require(store.pullConfirmation, sourceLocation: sourceLocation)
        let review = question.review
        #expect(review.ahead == 1 && review.behind == 1, sourceLocation: sourceLocation)
        #expect(review.upstream.ref == "refs/remotes/origin/main", sourceLocation: sourceLocation)
        #expect(review.upstreamName == "origin/main", sourceLocation: sourceLocation)
        #expect(fetches.value == 1, sourceLocation: sourceLocation)
        return question
    }
}
