import Foundation
import GitCore
import Testing

@testable import Gitter

@MainActor @Suite struct LocalMutationOutcomeTests {
    @Test(.timeLimit(.minutes(10))) func heldCommitAndRefreshPublishOnlyTheFinalResult() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "base\n", "base")
        try repo.write("a.txt", "edited\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }

        store.draft.subject = "A held commit"
        let commit = backend.hold(.commit)
        store.commit()
        try #require(await waitUntil("commit is held") { commit.waiting })
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
        #expect(store.localMutationOutcome(for: id) == nil)

        let refresh = backend.hold(.snapshot)
        commit.release()
        try #require(await waitUntil("the post-commit refresh is held") { refresh.waiting })
        #expect(store.activeLocalMutationID == id)
        #expect(store.localMutationOutcome(for: id) == nil)
        #expect(store.draft.subject == "A held commit")

        refresh.release()
        await waitUntilIdle(store)
        let outcome = try #require(store.localMutationOutcome(for: id))
        #expect(try repo.git("log", "-1", "--format=%s").contains("A held commit"))
        #expect(outcome.disposition == .completed)
        #expect(store.draft.subject.isEmpty)
        #expect(store.activeLocalMutationID == nil)
    }

    @Test(.timeLimit(.minutes(10))) func refreshFailureAfterCommitRequiresAttention() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "base\n", "base")
        try repo.write("a.txt", "edited\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }

        store.draft.subject = "Commit before a failed refresh"
        let commit = backend.hold(.commit)
        store.commit()
        try #require(await waitUntil("commit is held") { commit.waiting })
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
        backend.fail(.snapshot, with: SnapshotUnavailable())
        commit.release()
        await waitUntilIdle(store)

        let outcome = try #require(store.localMutationOutcome(for: id))
        #expect(outcome.disposition == .needsAttention)
        #expect(outcome.resultText?.contains("Commit finished") == true)
        #expect(outcome.resultText?.contains("snapshot unavailable") == true)
        #expect(try repo.git("log", "-1", "--format=%s").contains("Commit before a failed refresh"))
        #expect(store.draft.subject.isEmpty)
    }

    @Test(.timeLimit(.minutes(10))) func partialDiscardKeepsUndoInTheOutcome() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "base\n", "base")
        try repo.write("a.txt", "edited\n")
        try repo.write("u.txt", "untracked\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }

        store.requestDiscardAllUnstaged()
        try #require(await waitUntil("discard confirmation is ready") { store.activeSheet != nil })
        guard case .discard(let model) = store.activeSheet else {
            Issue.record("expected a discard confirmation")
            return
        }
        let first = backend.hold(.discard)
        let changed = Recorded(false)
        backend.hook(.discard, .after) {
            if !changed.exchange(true) { try repo.write("u.txt", "changed while discarding\n") }
        }
        store.confirmDiscard(model)
        try #require(await waitUntil("first discard is held") { first.waiting })
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
        first.release()
        await waitUntilIdle(store)

        let outcome = try #require(store.localMutationOutcome(for: id))
        #expect(outcome.disposition == .needsAttention)
        #expect(outcome.resultText?.contains("The untracked files were not moved to the Trash") == true)
        let recovery = try #require(outcome.recoveryNotice)
        #expect(store.stickyNotice == recovery)
        guard case .undoDiscard(let receipts) = recovery.actions.first else {
            Issue.record("Undo Discard was unavailable")
            return
        }
        #expect(receipts.flatMap(\.request.paths) == ["a.txt"])
        #expect(try repo.git("diff", "--", "a.txt").isEmpty)
        #expect(try String(contentsOf: repo.url.appending(path: "u.txt"), encoding: .utf8) == "changed while discarding\n")
    }

    @Test(.timeLimit(.minutes(10))) func haltedHistoryWithFailedSequenceReadRequiresAttention() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "base\n", "base")
        try repo.git("switch", "-c", "source")
        try repo.commit("b.txt", "first pick\n", "first pick")
        let first = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .newlines)
        try repo.commit("c.txt", "second pick\n", "second pick")
        let second = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .newlines)
        try repo.git("switch", "main")
        try repo.write("c.txt", "keep this untracked file\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }

        store.requestHistoryAction(.cherryPick, shas: [first, second])
        await waitUntilIdle(store)
        guard case .historyAction(let plan) = store.activeSheet else {
            Issue.record("expected a history confirmation")
            return
        }
        let run = backend.hold(.run)
        store.confirmHistoryAction(plan)
        try #require(await waitUntil("the history write is held") { run.waiting })
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
        backend.hook(.haltedSequence) { throw SequenceUnavailable() }
        run.release()
        await waitUntilIdle(store)

        let sequence = try await CLIGitBackend().haltedSequence(at: repo.url)
        #expect(sequence?.notApplied.map(\.sha) == [second])
        #expect(store.operationInProgress == nil)
        let outcome = try #require(store.localMutationOutcome(for: id))
        #expect(outcome.disposition == .needsAttention)
        #expect(outcome.resultText?.contains("sequence details unavailable") == true)
        #expect(outcome.resultText?.contains("Git stopped") == true)
    }

    @Test(.timeLimit(.minutes(10))) func planningHistorySerializesWithoutOwningALocalWrite() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "base\n", "base")
        try repo.commit("b.txt", "second\n", "second")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }

        let planning = backend.hold(.historyPlan)
        store.requestHistoryAction(.revert, shas: [try #require(store.headSha)])
        try #require(await waitUntil("the history plan is held") { planning.waiting })
        #expect(store.isMutating)
        #expect(store.activeLocalMutationID == nil)
        planning.release()
        await waitUntilIdle(store)
        try #require(store.activeSheet != nil)
    }

    @Test(.timeLimit(.minutes(10))) func planningRebaseSerializesWithoutOwningALocalWrite() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "base\n", "base")
        try repo.git("switch", "-c", "target")
        try repo.commit("b.txt", "target\n", "target")
        try repo.git("switch", "main")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }

        let planning = backend.hold(.rebasePlan)
        store.requestRebaseOnto("refs/heads/target")
        try #require(await waitUntil("the rebase plan is held") { planning.waiting })
        #expect(store.isMutating)
        #expect(store.activeLocalMutationID == nil)
        planning.release()
        await waitUntilIdle(store)
        try #require(store.activeSheet != nil)
    }

    @Test(.timeLimit(.minutes(10))) func pendingQuitPreservesStashConfirmation() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "base\n", "base")
        try repo.write("a.txt", "edited\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }

        store.requestStash()
        let sheet = try #require(store.activeSheet)
        store.setLocalQuitPending(true)
        store.confirmStash(message: "Save the edit", includeUntracked: false, onlySelected: false)
        #expect(store.activeSheet == sheet)
        #expect(try repo.git("stash", "list").isEmpty)

        store.setLocalQuitPending(false)
        store.confirmStash(message: "Save the edit", includeUntracked: false, onlySelected: false)
        await waitUntilIdle(store)
        #expect(try repo.git("stash", "list").contains("Save the edit"))
    }

    @Test(.timeLimit(.minutes(10))) func remotePushOwnsNoLocalMutation() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        _ = try HeldTransport.remoteOneCommitBehind(repo)
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }

        let push = backend.hold(.push)
        store.push()
        try #require(await waitUntil("push is held") { push.waiting })
        #expect(store.isMutating)
        #expect(store.activeLocalMutationID == nil)
        push.release()
        await waitUntilIdle(store)
        #expect(store.activeLocalMutationID == nil)
    }

    @Test(.timeLimit(.minutes(10))) func inPlaceOpenWaitsForTheOldMutationEvenAfterQuitIsCanceled() async throws {
        let first = try ScratchRepo()
        defer { first.remove() }
        try first.commit("a.txt", "base\n", "base")
        try first.write("a.txt", "edited\n")
        let second = try ScratchRepo()
        defer { second.remove() }
        try second.commit("b.txt", "new repository\n", "new repository")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(first, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }

        let refresh = backend.hold(.snapshot)
        store.draft.subject = "Commit in first repository"
        store.commit()
        let oldID = try #require(store.activeLocalMutationID)
        try #require(await waitUntil("the first repo's post-commit refresh is held") { refresh.waiting })
        store.setLocalQuitPending(true)
        store.open(second.url)
        #expect(store.root?.path == first.url.path)
        #expect(store.activeLocalMutationID == oldID)
        store.setLocalQuitPending(false)
        store.open(second.url)
        #expect(store.root?.path == first.url.path && store.activeLocalMutationID == oldID)
        refresh.release()
        await waitUntilIdle(store)

        store.open(second.url)
        await waitUntilIdle(store)
        #expect(store.root?.path == second.url.path)
        #expect(store.activeLocalMutationID == nil)
        #expect(store.localMutationOutcome(for: oldID) == nil)
        #expect(store.draft.subject.isEmpty)
    }

    @Test(.timeLimit(.minutes(10))) func pendingQuitFencesFreshLocalAndRemoteWrites() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        _ = try HeldTransport.remoteOneCommitBehind(repo)
        try repo.write("u.txt", "untracked\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }

        store.setLocalQuitPending(true)
        #expect(store.fetchBlockedReason == LocalMutationWording.quitPending)
        #expect(store.pullBlockedReason == LocalMutationWording.quitPending)
        #expect(store.pushBlockedReason == LocalMutationWording.quitPending)
        store.stageAll()
        store.push()
        await waitUntilIdle(store)
        #expect(try repo.git("diff", "--cached", "--name-only").isEmpty)
        #expect(try repo.git("rev-list", "--count", "origin/main..HEAD").trimmingCharacters(in: .newlines) == "1")

        store.setLocalQuitPending(false)
        store.stageAll()
        await waitUntilIdle(store)
        #expect(try repo.git("diff", "--cached", "--name-only").trimmingCharacters(in: .newlines) == "u.txt")
    }

    private struct SnapshotUnavailable: LocalizedError {
        var errorDescription: String? { "snapshot unavailable" }
    }

    private struct SequenceUnavailable: LocalizedError {
        var errorDescription: String? { "sequence details unavailable" }
    }
}

extension LocalMutationOutcomeTests {
    @Test(.timeLimit(.minutes(10))) func commitAcknowledgmentSurvivesAPostCommitHookSwitchingToUnbornHEAD() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a", "base\n", "base")
        try repo.write("a", "edited\n")
        let hook = repo.url.appending(path: ".git/hooks/post-commit")
        try "#!/bin/sh\nexec /usr/bin/git symbolic-ref HEAD refs/heads/after-hook\n"
            .write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        store.draft.subject = "Acknowledged before HEAD moved"
        store.commit()
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
        await waitUntilIdle(store)
        #expect(try repo.git("log", "-1", "--format=%s", "main").contains("Acknowledged before HEAD moved"))
        try repo.gitExpectingFailure("rev-parse", "--verify", "HEAD")
        #expect(store.localMutationOutcome(for: id)?.disposition == .completed)
        #expect(store.lastError == nil && store.draft.subject.isEmpty)
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func repeatedRecoveryBelongsOnlyToTheMutationThatPublishedIt(_ publishAgain: Bool) async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a", "base\n", "base")
        try repo.write("a", "edited\n")
        try repo.git("tag", "saved")
        let (store, cleanup) = await openedTestStore(repo, backend: TestBackend())
        defer { cleanup() }
        let tag = try #require(store.tag(named: "saved"))
        let receipt = TagReceipt(name: tag.name, objectID: tag.objectID, target: tag.sha)
        let original = TagWording.deletedNotice([receipt])
        store.showStickyNotice(original)
        if publishAgain {
            store.requestDeleteTag(tag)
            try #require(await waitUntil("Delete Tag confirmation") { store.activeSheet != nil })
            store.confirmDeleteTag(tag)
        } else {
            store.stageAll()
        }
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
        await waitUntilIdle(store)
        let outcome = try #require(store.localMutationOutcome(for: id))
        #expect(outcome.disposition == (publishAgain ? .needsAttention : .completed))
        #expect(outcome.recoveryNotice == (publishAgain ? original : nil))
        if publishAgain {
            let available = try #require(outcome.recoveryNotice?.actions.first)
            try repo.gitExpectingFailure("show-ref", "--verify", "refs/tags/saved")
            store.setLocalQuitPending(false)
            store.perform(available)
            await waitUntilIdle(store)
            #expect(try repo.git("rev-parse", "refs/tags/saved").trimmingCharacters(in: .newlines) == tag.objectID)
        }
    }

    @Test(.timeLimit(.minutes(10))) func stageAndUnstageClaimsNameTheirActions() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a", "base\n", "base")
        try repo.write("a", "edited\n")
        let (store, cleanup) = await openedTestStore(repo, backend: TestBackend())
        defer { cleanup() }
        store.stage(try #require(store.unstagedFiles.first))
        #expect(store.activeLocalMutationActionName == "Stage")
        await waitUntilIdle(store)
        store.unstage(try #require(store.stagedFiles.first))
        #expect(store.activeLocalMutationActionName == "Unstage")
        await waitUntilIdle(store)
        store.stageAll()
        #expect(store.activeLocalMutationActionName == "Stage All")
        await waitUntilIdle(store)
        store.unstageAll()
        #expect(store.activeLocalMutationActionName == "Unstage All")
        await waitUntilIdle(store)
    }
}
