import AppKit
import GitCore
import GitCoreTestSupport
import Testing

@testable import Gitter

extension QuitFlowTests {
    @MainActor @Suite struct LocalQuitFlowTests {
        @Test(.timeLimit(.minutes(10))) func quitWaitsBeforeCallingAppKit() async throws {
            let repo = try ScratchRepo()
            defer { repo.remove() }
            try repo.commit("a", "base\n", "base")
            try repo.write("a", "edited\n")
            let backend = TestBackend()
            let (store, cleanup) = await openedTestStore(repo, backend: backend)
            defer { cleanup() }
            defer { await releaseAndSettle([backend], [store]) }
            defer { QuitFlow.quitEnded() }

            store.draft.subject = "Held commit"
            let commit = backend.hold(.commit)
            store.commit()
            try #require(await waitUntil("commit reached Git") { commit.waiting })
            store.activeSheet = .rename("main")
            let recorder = Recorder()
            recorder.stores = [store]
            var env = recorder.environment(poll: .milliseconds(5), bound: .zero)
            var shown: LocalQuitPresentation?
            var choose: ((LocalQuitChoice) -> Void)?
            env.presentLocal = { shown = $0; choose = $1 }
            env.dismissLocal = {}
            let task = Task { await QuitFlow.run(.menu, environment: env) }
            try #require(await waitUntil("quit started") { QuitFlow.isUnderWay || recorder.terminates > 0 })
            #expect(recorder.terminates == 0)
            #expect(store.activeSheet == .rename("main"))
            #expect(store.isLocalQuitPending)
            #expect(await task.value == .localWork)
            try #require(await waitUntil("waiting surface") { shown?.phase == .waiting })
            let refresh = backend.hold(.snapshot)
            commit.release()
            try #require(await waitUntil("post-write refresh") { refresh.waiting })
            #expect(shown?.phase == .waiting)
            #expect(recorder.terminates == 0)
            refresh.release()
            try #require(await waitUntil("clean result") { shown?.phase == .clean })
            #expect(shown?.rows.first?.detail == "Commit finished")
            #expect(try repo.git("log", "-1", "--format=%s").contains("Held commit"))
            #expect(recorder.terminates == 0)
            choose?(.quitGitter)
            try #require(await waitUntil("AppKit asked") { recorder.terminates == 1 })
            #expect(store.activeSheet == nil)
            #expect(store.isLocalQuitPending, "writes stay fenced through AppKit's decision")
        }
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    @MainActor private final class WaitFixture {
        let windows = HiddenWindowRecorder()
        let registry: TestRegistry
        var state: LocalQuitPresentation?
        var choose: ((LocalQuitChoice) -> Void)?
        var terminations = 0
        var now = ContinuousClock.now
        var answerAppKit: (() -> Void)?
        var repos: [ScratchRepo] = []
        var backends: [TestBackend] = []
        var attached: [NSWindow] = []

        init() { registry = TestRegistry(hiddenWindows: windows.environment) }

        var environment: QuitFlow.Environment {
            QuitFlow.Environment(stores: { self.registry.registry.stores }, sheetsAttached: { false },
                terminate: {
                    self.terminations += 1
                    if let answer = self.answerAppKit { answer() } else { QuitFlow.delegateWasAsked() }
                }, beep: {}, now: { self.now }, localWaitBound: .seconds(10),
                presentLocal: { self.state = $0; self.choose = $1 }, dismissLocal: { self.state = nil })
        }

        func makeRepo(_ name: String = "repo") throws -> ScratchRepo {
            let repo = try ScratchRepo(name)
            repos.append(repo)
            return repo
        }

        func attach(_ repo: ScratchRepo) async -> (RepositoryStore, TestBackend) {
            let (store, backend, window) = await HiddenWindowTests.attachedStore(repo, in: registry)
            backends.append(backend)
            attached.append(window)
            return (store, backend)
        }

        func heldCommit() async throws -> (store: RepositoryStore, hold: StuckCall) {
            let repo = try makeRepo()
            try repo.commit("a.txt", "base\n", "base")
            try repo.write("a.txt", "edited\n")
            let (store, backend) = await attach(repo)
            let hold = backend.hold(.commit)
            store.draft.subject = "Held commit"
            store.commit()
            try #require(await waitUntil("the real commit call") { hold.waiting })
            return (store, hold)
        }

        func finish() async {
            QuitFlow.quitEnded()
            await releaseAndSettle(backends, registry.registry.stores)
            registry.remove()
            for repo in repos { repo.remove() }
        }
    }

    @Test(.timeLimit(.minutes(10))) func heldAppleEventsAreResolvedExactlyOnce() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let (store, hold) = try await fixture.heldCommit()
        let (replies, restore) = QuitFlowTests.RecordingReplies.install()
        defer { restore(); AppModel.windows.endAppTermination() }
        QuitFlow.holdCurrentQuitEvent()
        #expect(await QuitFlow.run(.appleEvent, environment: fixture.environment) == .localWork)
        try #require(await waitUntil("the waiting choice") { fixture.state?.phase == .waiting })
        let stale = try #require(fixture.choose)
        QuitFlow.holdCurrentQuitEvent()
        #expect(await QuitFlow.run(.appleEvent, environment: fixture.environment) == .ignoredAlreadyUnderWay)
        #expect(QuitFlow.applicationShouldTerminate(environment: fixture.environment) == .terminateCancel)
        #expect(replies.answers.isEmpty)
        stale(.cancelQuit)
        #expect(replies.answers == [.init(1, -128), .init(2, -128)])
        #expect(store.isMutating && !store.isLocalQuitPending)

        QuitFlow.holdCurrentQuitEvent()
        #expect(await QuitFlow.run(.appleEvent, environment: fixture.environment) == .localWork)
        stale(.cancelQuit)
        #expect(store.isLocalQuitPending)
        #expect(replies.answers.count == 2)
        hold.release()
        try #require(await waitUntil("clean retry") { fixture.state?.phase == .clean })
        fixture.answerAppKit = { [unowned fixture] in
            #expect(QuitFlow.applicationShouldTerminate(environment: fixture.environment) == .terminateNow)
        }
        fixture.choose?(.quitGitter)
        try #require(await waitUntil("the accepted reply") { replies.answers.count == 3 })
        #expect(replies.answers == [.init(1, -128), .init(2, -128), .init(3, 0)])
        #expect(fixture.terminations == 1)
    }

    @Test(.timeLimit(.minutes(10))) func directDelegateHandsOffToTheExistingWait() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let (store, hold) = try await fixture.heldCommit()
        #expect(QuitFlow.applicationShouldTerminate(environment: fixture.environment) == .terminateCancel)
        #expect(QuitFlow.applicationShouldTerminate(environment: fixture.environment) == .terminateCancel)
        #expect(store.isLocalQuitPending)
        hold.release()
        try #require(await waitUntil("direct quit result") { fixture.state?.phase == .clean })
        #expect(fixture.state?.rows.count == 1)
        fixture.choose?(.keepOpen)
        #expect(!store.isLocalQuitPending && !QuitFlow.isUnderWay)
        #expect(fixture.terminations == 0)
    }

    @Test(.timeLimit(.minutes(10))) func timeoutKeepsGitRunning() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let (store, hold) = try await fixture.heldCommit()
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        try #require(await waitUntil("the initial wait") { fixture.state?.phase == .waiting })
        fixture.now += .seconds(11)
        try #require(await waitUntil("timeout") { fixture.state?.phase == .attention })
        #expect(fixture.state?.rows.first?.detail.contains("still running") == true)
        #expect(!store.isLocalQuitPending && !QuitFlow.isUnderWay)
        #expect(store.isMutating && hold.waiting)
        #expect(fixture.terminations == 0)
        hold.release()
        await waitUntilIdle(store)
        #expect(try fixture.repos[0].git("log", "-1", "--format=%s").contains("Held commit"))
    }

    @Test(.timeLimit(.minutes(10))) func hiddenStoreFinishingFirstRetainsItsResult() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let first = try await fixture.heldCommit()
        let second = try await fixture.heldCommit()
        let firstID = try #require(first.store.activeLocalMutationID)
        fixture.registry.registry.hide(first.store)
        let generation = first.store.generation
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        first.store.open(fixture.repos[1].url)
        #expect(first.store.generation == generation)
        first.hold.release()
        try #require(await waitUntil("the hidden result alongside a busy second store") {
            fixture.state?.rows.contains { $0.store == ObjectIdentifier(first.store) && $0.status == .completed } == true
        })
        #expect(fixture.state?.phase == .waiting)
        #expect(!first.store.isClosed && first.store.isHidden)
        #expect(fixture.windows.closed.isEmpty && fixture.windows.alerts.isEmpty)
        second.hold.release()
        try #require(await waitUntil("both results") { fixture.state?.phase == .clean })
        #expect(fixture.state?.rows.count == 2)
        #expect(fixture.state?.rows.first?.mutation == firstID)
        let newStore = fixture.registry.registry.makeStore()
        fixture.choose?(.quitGitter)
        newStore.open(fixture.repos[0].url)
        #expect(newStore.root?.path == fixture.repos[0].url.path && newStore.isLocalQuitPending)
        await waitUntilIdle(newStore)
        newStore.stageAll()
        #expect(!newStore.isMutating)
        try #require(await waitUntil("the confirmed terminate") { fixture.terminations == 1 })
        QuitGuard.calledOff(reply: { _ in })
        #expect(!newStore.isLocalQuitPending)
    }

    @Test(.timeLimit(.minutes(10))) func remoteFailureDuringLocalWaitKeepsAppOpen() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let local = try await fixture.heldCommit()
        let repo = try fixture.makeRepo("remote")
        try HiddenWindowTests.refusingRemote(repo)
        let (remote, backend) = await fixture.attach(repo)
        let push = backend.hold(.push)
        remote.push()
        try #require(await waitUntil("the push is held") { push.waiting })
        fixture.registry.registry.hide(remote)
        remote.activeSheet = .rename("main")
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        local.hold.release()
        try #require(await waitUntil("clean local result while push is active") { fixture.state?.phase == .clean })
        let stale = try #require(fixture.choose)
        push.release()
        try #require(await waitUntil("the rejected push") { fixture.state?.phase == .attention })
        #expect(fixture.state?.rows.map(\.status) == [.completed, .attention])
        #expect(fixture.state?.rows.last?.detail.contains("refused") == true)
        stale(.quitGitter)
        #expect(fixture.terminations == 0 && !QuitFlow.isUnderWay)
        #expect(remote.isHidden && !remote.isClosed)
        fixture.choose?(.showRepository(ObjectIdentifier(remote)))
        #expect(!remote.isHidden && !remote.isClosed)
        #expect(fixture.windows.alerts.isEmpty)
        #expect(fixture.windows.fronted == [fixture.attached[1]])
        #expect(remote.activeSheet == .rename("main"))
        #expect(remote.lastError?.contains("refused") == true)
    }

    @Test(.timeLimit(.minutes(10))) func pullAlreadyFetchingFinishesItsLocalIntegration() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let local = try await fixture.heldCommit()
        let repo = try fixture.makeRepo("pull")
        try HeldTransport.remoteOneCommitBehind(repo)
        let sha = try repo.git("rev-parse", "HEAD")
        try repo.git("push", "origin", "main")
        try repo.git("reset", "--hard", "HEAD~1")
        try repo.git("update-ref", "refs/remotes/origin/main", "HEAD")
        let (store, backend) = await fixture.attach(repo)
        let fetch = backend.hold(.fetch)
        store.pull()
        try #require(await waitUntil("pull's fetch") { fetch.waiting })
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        local.hold.release()
        fetch.release()
        try #require(await waitUntil("both writes finished") { fixture.state?.phase == .clean })
        #expect(try repo.git("rev-parse", "HEAD") == sha)
        #expect(fixture.state?.rows.count == 2)
        #expect(fixture.state?.rows.last?.mutation != nil)
        #expect(fixture.terminations == 0)
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    @Test(.timeLimit(.minutes(10))) func confirmedLocalHousekeepingWaitsForItsReceipt() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let repo = try fixture.makeRepo()
        try HeldTransport.remoteOneCommitBehind(repo)
        let (store, backend) = await fixture.attach(repo)
        store.requestRenameRemote("origin")
        let rename = backend.hold(.renameRemote)
        store.confirmRenameRemote("origin", to: "archive")
        try #require(await waitUntil("the confirmed remote rename") { rename.waiting })
        try #require(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        let id = try #require(store.activeLocalMutationID)
        let refresh = backend.hold(.snapshot)
        rename.release()
        try #require(await waitUntil("rename post-write refresh") { refresh.waiting })
        #expect(fixture.state?.phase == .waiting)
        refresh.release()
        try #require(await waitUntil("rename receipt") { fixture.state?.phase == .clean })
        #expect(fixture.state?.rows.first?.mutation == id)
        #expect(fixture.state?.rows.first?.detail.contains("archive") == true)
        #expect(fixture.terminations == 0)
        #expect(try repo.git("remote").trimmingCharacters(in: .newlines) == "archive")
    }

    @Test(.timeLimit(.minutes(10))) func confirmedQuitStillAsksAboutLiveDrafts() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let local = try await fixture.heldCommit()
        let repo = try ResolverStoreTests.stoppedMerge()
        fixture.repos.append(repo)
        let (store, _) = await fixture.attach(repo)
        _ = try #require(await ResolverDraftGuardTests.changedDraft(store, "a.txt"))
        let drafts = store.resolverDrafts
        let previous = QuitGuard.environment
        defer { QuitGuard.environment = previous }
        var answer: ((NSApplication.ModalResponse) -> Void)?
        var replies: [Bool] = []
        QuitGuard.environment = .init(present: { _, _, callback in answer = callback }, reply: { replies.append($0) })
        fixture.answerAppKit = { [unowned fixture] in
            #expect(QuitFlow.applicationShouldTerminate(environment: fixture.environment) == .terminateLater)
        }
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        local.hold.release()
        try #require(await waitUntil("commit finished with drafts still open") { fixture.state?.phase == .clean })
        fixture.choose?(.quitGitter)
        try #require(await waitUntil("the draft question") { answer != nil })
        answer?(.alertFirstButtonReturn)
        #expect(replies == [false])
        #expect(store.resolverDrafts == drafts)
        #expect(!store.isLocalQuitPending && !QuitFlow.isUnderWay)
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    @Test(.timeLimit(.minutes(10))) func aFailedPushStillChecksTheRemoteWhileQuitWaits() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let local = try await fixture.heldCommit()
        let repo = try fixture.makeRepo("verification")
        try HeldTransport.remoteOneCommitBehind(repo)
        let (remote, backend) = await fixture.attach(repo)
        let push = backend.hold(.push)
        let fetch = backend.hold(.fetch)
        remote.push()
        try #require(await waitUntil("the original push") { push.waiting })
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        remote.cancelRemoteActivity()
        push.release()
        try #require(await waitUntil("the canceled write started its verification fetch") { fetch.waiting })
        #expect(remote.isLocalQuitPending && remote.remoteActivity?.kind == .fetch)
        fetch.release()
        local.hold.release()
        try #require(await waitUntil("the unknown remote outcome") { fixture.state?.phase == .attention })
        #expect(fixture.terminations == 0)
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    @Test(.timeLimit(.minutes(10))) func showRepositoryReopensAClosedRemoteOwner() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let local = try await fixture.heldCommit()
        let repo = try fixture.makeRepo("already-closed")
        try HiddenWindowTests.refusingRemote(repo)
        let (remote, backend) = await fixture.attach(repo)
        let push = backend.hold(.push)
        remote.push()
        try #require(await waitUntil("the closing store's push") { push.waiting })
        fixture.registry.registry.windowClosed(remote)
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        push.release()
        local.hold.release()
        try #require(await waitUntil("the closed store's error") { fixture.state?.phase == .attention })
        fixture.choose?(.showRepository(ObjectIdentifier(remote)))
        #expect(fixture.registry.registry.pendingOpen?.path == repo.url.path)
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    @Test(.timeLimit(.minutes(10))) func ordinaryQuitFencesWritesFromSheetDrainThroughRemoteQuestion() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let repo = try fixture.makeRepo()
        try repo.commit("a", "base\n", "base")
        try repo.write("a", "edit\n")
        let (idle, backend) = await fixture.attach(repo)
        let remote = try fixture.makeRepo("pushing")
        try HeldTransport.remoteOneCommitBehind(remote)
        let (pushing, pushBackend) = await fixture.attach(remote)
        let push = pushBackend.hold(.push)
        pushing.push()
        try #require(await waitUntil("push reached the backend") { push.waiting })

        let prior = QuitGuard.environment
        defer { QuitGuard.environment = prior }
        var answer: ((NSApplication.ModalResponse) -> Void)?
        var replies: [Bool] = []
        QuitGuard.environment = .init(present: { _, _, reply in answer = reply }, reply: { replies.append($0) })
        let attached = Recorded(true)
        var polled = false
        var environment = fixture.environment
        environment.now = { .now }
        environment.sheetsAttached = { polled = true; return attached.value }
        fixture.answerAppKit = { [unowned fixture] in
            #expect(QuitFlow.applicationShouldTerminate(environment: fixture.environment) == .terminateLater)
        }
        let quit = Task { await QuitFlow.run(.menu, environment: environment) }
        try #require(await waitUntil("ordinary quit is draining its sheet") { polled })
        idle.draft.subject = "Commit after cancellation"
        idle.commit()
        #expect(idle.activeLocalMutationID == nil)
        attached.set(false)
        #expect(await quit.value == .terminateCalled)
        let cancel = try #require(answer)
        let newStore = fixture.registry.registry.makeStore()
        #expect(newStore.isLocalQuitPending && idle.isLocalQuitPending)
        idle.commit()
        #expect(idle.activeLocalMutationID == nil)
        cancel(.alertThirdButtonReturn)
        #expect(replies == [false] && !newStore.isLocalQuitPending && !idle.isLocalQuitPending)
        await waitUntilIdle(idle)
        #expect(!backend.calls.contains(.commit))
        idle.commit()
        await waitUntilIdle(idle)
        #expect(backend.calls.filter { $0 == .commit }.count == 1)
        #expect(try repo.git("log", "-1", "--format=%s").contains("Commit after cancellation"))
    }

    enum ParkedPullChange: CaseIterable { case unchanged, checkedOutBranch, headTip, configuredUpstream, upstreamTip }

    @Test(.timeLimit(.minutes(10)), arguments: ParkedPullChange.allCases)
    func directRemoteQuitParksPullIntegrationUntilCanceled(_ change: ParkedPullChange) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let pushingRepo = try fixture.makeRepo("pushing")
        try HeldTransport.remoteOneCommitBehind(pushingRepo)
        let (pushing, pushBackend) = await fixture.attach(pushingRepo)
        let push = pushBackend.hold(.push)
        pushing.push()
        try #require(await waitUntil("push is active") { push.waiting })
        let repo = try fixture.makeRepo("pulling")
        try HeldTransport.remoteOneCommitBehind(repo)
        let ahead = try repo.git("rev-parse", "HEAD")
        try repo.git("push", "origin", "main")
        try repo.git("reset", "--hard", "HEAD~1")
        let original = try repo.git("rev-parse", "HEAD")
        try repo.git("update-ref", "refs/remotes/origin/main", "HEAD")
        let (pulling, backend) = await fixture.attach(repo)
        let fetch = backend.hold(.fetch)
        pulling.pull()
        try #require(await waitUntil("pull is fetching") { fetch.waiting })

        let prior = QuitGuard.environment
        defer { QuitGuard.environment = prior }
        var answer: ((NSApplication.ModalResponse) -> Void)?
        QuitGuard.environment = .init(present: { _, _, reply in answer = reply }, reply: { _ in })
        #expect(QuitFlow.applicationShouldTerminate(environment: fixture.environment) == .terminateLater)
        let cancel = try #require(answer)
        fetch.release()
        await waitUntilSettled(pulling)
        #expect(try repo.git("rev-parse", "HEAD") == original)
        #expect(!backend.calls.contains(.merge))
        #expect(fixture.state == nil)
        let window = try #require(fixture.registry.registry.window(of: pulling))
        #expect(window.delegate?.windowShouldClose?(window) == false && pulling.isHidden)
        var expectedHead = original
        switch change {
        case .unchanged: expectedHead = ahead
        case .headTip:
            try repo.git("commit", "--allow-empty", "-m", "External commit")
            expectedHead = try repo.git("rev-parse", "HEAD")
        case .checkedOutBranch:
            try repo.git("switch", "-c", "different-branch")
            try repo.git("branch", "--set-upstream-to=origin/main")
        case .configuredUpstream:
            try repo.git("branch", "replacement", "origin/main")
            try repo.git("branch", "--set-upstream-to=replacement")
        case .upstreamTip:
            try repo.git("update-ref", "refs/remotes/origin/main", "HEAD")
        }
        let validation = backend.hold(.snapshot)
        cancel(.alertThirdButtonReturn)
        #expect(pulling.isMutating)
        try #require(await waitUntil("replayed Pull is validating its target") { validation.waiting })
        #expect(!backend.calls.contains(.merge))
        validation.release()
        await waitUntilSettled(pulling)
        #expect(try repo.git("rev-parse", "HEAD") == expectedHead)
        #expect(backend.calls.filter { $0 == .merge }.count == (change == .unchanged ? 1 : 0))
        if change != .unchanged { #expect(pulling.lastError?.contains("Pull again") == true) }
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func lateScheduledTerminationPreservesTheAttentionResult(delivered: Bool) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        defer { AppModel.windows.endAppTermination() }
        let (replies, restore) = QuitFlowTests.RecordingReplies.install()
        defer { restore() }
        let local = try await fixture.heldCommit()
        let repo = try fixture.makeRepo("refusing")
        try HiddenWindowTests.refusingRemote(repo)
        let (remote, backend) = await fixture.attach(repo)
        let push = backend.hold(.push)
        remote.push()
        try #require(await waitUntil("push reached the backend") { push.waiting })
        var queued: (() -> Void)?
        var polledAfterRejection = false
        var environment = fixture.environment
        environment.bound = .seconds(60)
        environment.scheduleTermination = { queued = $0 }
        environment.now = {
            if fixture.terminations == 1 && remote.lastLaneMessageToRead != nil { polledAfterRejection = true }
            return .now
        }
        fixture.answerAppKit = {} // The delegate is driven after the rejection and its next poll.
        QuitFlow.holdCurrentQuitEvent()
        #expect(await QuitFlow.run(.appleEvent, environment: environment) == .localWork)
        local.hold.release()
        try #require(await waitUntil("clean result") { fixture.state?.phase == .clean })
        fixture.choose?(.quitGitter)
        try #require(await waitUntil("termination queued for the regular run loop") { queued != nil })
        if delivered { queued?() }
        push.release()
        await waitUntilSettled(remote)
        let detail = try #require(remote.lastLaneMessageToRead)
        if delivered {
            try #require(await waitUntil("a post-delivery poll saw the rejection") {
                polledAfterRejection || fixture.state?.phase == .attention
            })
            #expect(polledAfterRejection && QuitFlow.isUnderWay && replies.answers.isEmpty)
            #expect(QuitFlow.applicationShouldTerminate(environment: environment) == .terminateCancel)
        } else {
            try #require(await waitUntil("unread rejection cancels the queued quit") { fixture.state?.phase == .attention })
        }
        let attention = try #require(fixture.state)
        #expect(attention.phase == .attention)
        #expect(attention.rows.contains { $0.store == ObjectIdentifier(remote) && $0.detail == detail })
        queued?()
        #expect(fixture.terminations == (delivered ? 1 : 0))
        #expect(fixture.state == attention && !QuitFlow.isUnderWay && !remote.isLocalQuitPending)
        #expect(replies.answers == [.init(1, -128)])
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func delayedDeliveryCannotClaimTheNextQuitRequest(deliveredBeforeTimeout: Bool) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        defer { AppModel.windows.endAppTermination() }
        let (replies, restore) = QuitFlowTests.RecordingReplies.install()
        defer { restore() }
        var queued: [() -> Void] = []
        var timedOut = fixture.environment
        timedOut.registry = fixture.registry.registry
        timedOut.now = { .now }
        timedOut.scheduleTermination = {
            queued.append($0)
            if deliveredBeforeTimeout { $0() }
        }
        fixture.answerAppKit = {}
        timedOut.bound = .zero
        QuitFlow.holdCurrentQuitEvent()
        #expect(await QuitFlow.run(.appleEvent, environment: timedOut) == .terminateCalled)
        try #require(queued.count == 1 && !QuitFlow.isUnderWay && replies.answers == [.init(1, -128)])
        let deliveries = deliveredBeforeTimeout ? 1 : 0
        #expect(fixture.terminations == deliveries)
        var replacement = timedOut
        replacement.bound = .seconds(60)
        replacement.scheduleTermination = { queued.append($0) }
        var decisions: [NSApplication.TerminateReply] = []
        fixture.answerAppKit = { [unowned fixture] in
            decisions.append(QuitFlow.applicationShouldTerminate(environment: fixture.environment))
        }
        QuitFlow.holdCurrentQuitEvent()
        let second = Task { await QuitFlow.run(.appleEvent, environment: replacement) }
        try #require(await waitUntil("a new request queued its delivery") { queued.count == 2 })
        let newStore = fixture.registry.registry.makeStore()
        #expect(newStore.isLocalQuitPending, "first repository window opened during Quit")
        queued[0]()
        #expect(fixture.terminations == deliveries)
        if deliveredBeforeTimeout {
            #expect(QuitFlow.applicationShouldTerminate(environment: replacement) == .terminateCancel)
            #expect(replies.answers == [.init(1, -128)] && newStore.isLocalQuitPending)
        }
        queued[1]()
        #expect(await second.value == .terminateCalled)
        #expect(fixture.terminations == deliveries + 1 && decisions == [.terminateNow])
        #expect(replies.answers == [.init(1, -128), .init(2, 0)])
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    @Test(.timeLimit(.minutes(10))) func worktreeOpenKeepsTheWritingWindowAndRoutesAnExistingDestination() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let repo = try fixture.makeRepo()
        try repo.commit("a", "base\n", "base")
        let other = repo.directory.appending(path: "linked")
        try repo.git("worktree", "add", "-b", "linked", other.path)
        try repo.write("a", "edited\n")
        let (store, backend) = await fixture.attach(repo)
        let linked = try #require(store.worktrees.first { !$0.isMain })
        let hold = backend.hold(.commit)
        store.draft.subject = "Original repository"
        store.commit()
        try #require(await waitUntil("commit is held") { hold.waiting })
        let id = try #require(store.activeLocalMutationID)
        store.openWorktree(linked)
        #expect(store.root?.path == repo.url.path && store.activeLocalMutationID == id)
        guard store.activeLocalMutationID == id else { return }
        #expect(store.lastError != nil)
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        let newStore = fixture.registry.registry.makeStore(backend: TestBackend())
        newStore.openInPlace(other)
        await waitUntilIdle(newStore)
        #expect(newStore.root?.path == other.path && newStore.isLocalQuitPending)
        newStore.stageAll()
        #expect(newStore.activeLocalMutationID == nil)
        try #require(await waitUntil("waiting for original commit") { fixture.state?.phase == .waiting })
        fixture.choose?(.cancelQuit)
        #expect(newStore.root?.path == other.path && !newStore.isLocalQuitPending)
        guard case .front(let destination) = store.openWorktree(linked) else {
            Issue.record("Open Worktree should activate its existing destination")
            return
        }
        #expect(destination === newStore && store.activeLocalMutationID == id)
    }

    enum PullEnd: CaseIterable { case upToDate, stopFetching, stopRefreshing }

    @Test(.timeLimit(.minutes(10)), arguments: PullEnd.allCases)
    func pullReceiptOutlivesItsOwnNotice(_ end: PullEnd) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let local = try await fixture.heldCommit()
        let repo = try fixture.makeRepo("pull")
        try HeldTransport.remoteOneCommitBehind(repo)
        try repo.git("push", "origin", "main")
        let (store, backend) = await fixture.attach(repo)
        let gate = backend.hold(end == .stopRefreshing ? .snapshot : .fetch)
        store.pull()
        try #require(await waitUntil("pull reached its held call") { gate.waiting })
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        if end != .upToDate { store.cancelRemoteActivity() }
        gate.release()
        await waitUntilSettled(store)
        let detail = try #require(store.notice?.text ?? store.stickyNotice?.text)
        store.dismissNotice()
        store.showNotice("A later unrelated notice")
        local.hold.release()
        try #require(await waitUntil("terminal results") { fixture.state.map { $0.phase != .waiting } == true })
        let row = try #require(fixture.state?.rows.first { $0.store == ObjectIdentifier(store) })
        #expect(row.detail == detail)
        #expect(row.status == (end == .upToDate ? .completed : .attention))
        #expect(fixture.state?.phase == (end == .upToDate ? .clean : .attention))
        if end == .upToDate, row.detail == detail {
            store.dismissNotice()
            fixture.choose?(.quitGitter)
            #expect(await waitUntil("one deliberate Quit confirmed") { fixture.terminations == 1 })
        }
    }

    @Test(.timeLimit(.minutes(10))) func successfulPushWithFailedRefreshKeepsItsRepositoryAvailable() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let local = try await fixture.heldCommit()
        let repo = try fixture.makeRepo("push")
        try HeldTransport.remoteOneCommitBehind(repo)
        let (store, backend) = await fixture.attach(repo)
        let push = backend.hold(.push)
        store.push()
        try #require(await waitUntil("push is held") { push.waiting })
        fixture.registry.registry.hide(store)
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        backend.fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: "snapshot unavailable"))
        let messagesBefore = store.laneMessagesToRead
        push.release()
        await waitUntilSettled(store)
        #expect(QuitGuard.storeCallingOff([store], before: [messagesBefore]) === store)
        #expect(QuitGuard.storeCallingOff([store], before: [store.laneMessagesToRead]) == nil)
        local.hold.release()
        try #require(await waitUntil("finished local result") { fixture.state.map { $0.phase != .waiting } == true })
        #expect(fixture.state?.phase == .attention)
        let row = try #require(fixture.state?.rows.first { $0.store == ObjectIdentifier(store) })
        #expect(row.detail.contains("snapshot unavailable") && row.detail.localizedCaseInsensitiveContains("pushed"))
        #expect(row.status == .attention)
        #expect(try repo.git("ls-remote", "origin", "refs/heads/main").hasPrefix(repo.git("rev-parse", "HEAD").trimmingCharacters(in: .newlines)))
        fixture.choose?(.showRepository(ObjectIdentifier(store)))
        #expect(!store.isHidden && store.lastError?.contains("snapshot unavailable") == true)
        #expect(fixture.terminations == 0)
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func composerEditsSurviveAnAcknowledgedCommit(_ cancelsQuit: Bool) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let local = try await fixture.heldCommit()
        if cancelsQuit {
            #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
            try #require(await waitUntil("waiting") { fixture.state?.phase == .waiting })
            fixture.choose?(.cancelQuit)
        }
        // The ordinary case changes even though the submitted, trimmed Git message is identical.
        let subject = cancelsQuit ? "Next message" : "Held commit"
        let body = cancelsQuit ? "New body" : "  "
        local.store.draft.subject = subject
        local.store.draft.body = body
        local.hold.release()
        await waitUntilIdle(local.store)
        #expect(try fixture.repos[0].git("log", "-1", "--format=%s").contains("Held commit"))
        #expect(local.store.draft.subject == subject && local.store.draft.body == body)
    }

    @Test(.timeLimit(.minutes(10))) func bothHiddenAttentionOwnersCanBeRevealed() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let first = try await fixture.heldCommit()
        let second = try await fixture.heldCommit()
        for (index, store) in [first.store, second.store].enumerated() {
            fixture.registry.registry.hide(store)
            fixture.backends[index].fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: "refresh failed"))
        }
        #expect(await QuitFlow.run(.menu, environment: fixture.environment) == .localWork)
        first.hold.release()
        second.hold.release()
        try #require(await waitUntil("both rows need attention") { fixture.state?.phase == .attention })
        #expect(fixture.state?.rows.filter { $0.status == .attention }.count == 2)
        fixture.choose?(.showRepository(ObjectIdentifier(second.store)))
        #expect(second.store.isHidden == false && first.store.isHidden)
        fixture.choose?(.showRepository(ObjectIdentifier(first.store)))
        #expect(!first.store.isHidden && !second.store.isHidden)
        #expect(fixture.windows.fronted == [fixture.attached[1], fixture.attached[0]])
        fixture.choose?(.keepOpen)
        #expect(fixture.state == nil && fixture.terminations == 0)
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    enum SheetPush: CaseIterable { case clean, rejected, refreshFailed }

    @Test(.timeLimit(.minutes(10)), arguments: SheetPush.allCases)
    func ordinaryQuitKeepsThePushResultThroughSheetDismissal(_ ending: SheetPush) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        defer { AppModel.windows.endAppTermination() }
        let prior = QuitGuard.environment
        var alerts: [String] = []
        QuitGuard.environment = .init(present: { alert, _, _ in alerts.append(alert.informativeText) },
                                      reply: { _ in Issue.record("Unexpected deferred reply") })
        defer { QuitGuard.environment = prior }
        let repo = try fixture.makeRepo("pushing")
        if ending == .refreshFailed {
            try HeldTransport.remoteOneCommitBehind(repo)
        } else {
            try HiddenWindowTests.refusingRemote(repo)
        }
        var unrelatedRead: (RepositoryStore, StuckCall)?
        if ending == .clean {
            let reading = try fixture.makeRepo("reading")
            try HeldTransport.remoteOneCommitBehind(reading)
            try reading.git("remote", "set-url", "origin", reading.directory.appending(path: "missing.git").path)
            let (reader, backend) = await fixture.attach(reading)
            let fetch = backend.hold(.fetch)
            reader.fetch(remote: "origin")
            try #require(await waitUntil("the other window is fetching") { fetch.waiting })
            unrelatedRead = (reader, fetch)
        }
        let (store, backend) = await fixture.attach(repo)
        let previous = try repo.git("rev-parse", "HEAD~1")
        let head = try repo.git("rev-parse", "HEAD")
        if ending == .clean {
            store.push()
            await waitUntilSettled(store)
            try #require(store.lastLaneMessageToRead?.contains("refused by the test") == true)
            let origin = try repo.git("remote", "get-url", "origin").trimmingCharacters(in: .newlines)
            try FileManager.default.removeItem(at: URL(fileURLWithPath: origin).appending(path: "hooks/pre-receive"))
        }
        let push = backend.hold(.push)
        store.push()
        try #require(await waitUntil("push is in progress") { push.waiting })
        if ending == .refreshFailed {
            backend.fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: "verification unavailable"))
        }
        store.activeSheet = .rename("main")
        var sawDismissal = false
        var pollsAfterPush = 0
        let bound = Duration.seconds(60)
        var environment = fixture.environment
        environment.bound = bound
        // Give the completed push a poll before expiring a sheet that would otherwise hang the test.
        environment.now = { .now + (pollsAfterPush > 1 ? bound : .zero) }
        environment.sheetsAttached = {
            sawDismissal = store.activeSheet == nil
            if store.remoteActivity == nil { pollsAfterPush += 1 }
            return ending == .refreshFailed || store.remoteActivity != nil
        }
        var decisions: [NSApplication.TerminateReply] = []
        fixture.answerAppKit = { [unowned fixture] in
            decisions.append(QuitFlow.applicationShouldTerminate(environment: fixture.environment))
        }
        let attempt = Task { await QuitFlow.run(.menu, environment: environment) }
        try #require(await waitUntil("Quit is draining the dismissed sheet") { sawDismissal })
        #expect(store.isLocalQuitPending && fixture.state == nil)
        if let (reader, fetch) = unrelatedRead {
            fetch.release()
            await waitUntilSettled(reader)
            try #require(reader.lastLaneMessageToRead != nil)
        }
        push.release()
        let outcome = await attempt.value
        #expect(pollsAfterPush <= 1)
        await waitUntilSettled(store)
        let expected = ending == .rejected ? previous : head
        #expect(try repo.git("ls-remote", "origin", "refs/heads/main").hasPrefix(expected.trimmingCharacters(in: .newlines)))
        if ending == .refreshFailed {
            let receipt = try #require(store.lastLaneMessageToRead)
            #expect(receipt.localizedCaseInsensitiveContains("pushed") && receipt.contains("verification unavailable"))
            #expect(alerts == ["pushing: \(receipt)"])
        } else {
            #expect(alerts.isEmpty)
        }
        if ending == .clean {
            #expect(decisions == [.terminateNow] && outcome == .terminateCalled)
        } else {
            #expect(outcome == .remoteWriteNeedsAttention && decisions.isEmpty)
            #expect(!QuitFlow.isUnderWay && !store.isLocalQuitPending)
            let detail = try #require(store.lastError)
            #expect(detail.contains(ending == .rejected ? "refused by the test" : "verification unavailable"))
            #expect(fixture.state == nil)
        }
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func failedWriteExpiresQueuedQuitAndAnswersOnlyItsEvents(deliverBeforeNextPoll: Bool) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        defer { AppModel.windows.endAppTermination() }
        let prior = QuitGuard.environment
        var deferred: [Bool] = []
        QuitGuard.environment = .init(present: { _, _, _ in Issue.record("Unexpected quit prompt") },
                                      reply: { deferred.append($0) })
        defer { QuitGuard.environment = prior }
        let (replies, restore) = QuitFlowTests.RecordingReplies.install()
        defer { restore() }
        let repo = try fixture.makeRepo("refusing")
        try HiddenWindowTests.refusingRemote(repo)
        let (store, backend) = await fixture.attach(repo)
        let hold = backend.hold(.push)
        store.push()
        try #require(await waitUntil("push is running") { hold.waiting })
        var queued: [() -> Void] = []
        let bound = Duration.seconds(60)
        var pollsAfterRejection = 0
        var environment = fixture.environment
        environment.bound = bound
        // The first poll can call off Quit. The next expires a request that missed the receipt.
        environment.now = {
            if store.lastLaneMessageToRead != nil { pollsAfterRejection += 1 }
            return .now + (pollsAfterRejection > 1 ? bound : .zero)
        }
        environment.scheduleTermination = { queued.append($0) }
        if deliverBeforeNextPoll { environment.poll = .seconds(60) }
        fixture.answerAppKit = { [unowned fixture] in
            #expect(QuitFlow.applicationShouldTerminate(environment: fixture.environment) == .terminateNow)
        }
        QuitFlow.holdCurrentQuitEvent()
        let first = Task { await QuitFlow.run(.appleEvent, environment: environment) }
        try #require(await waitUntil("first termination was queued") { queued.count == 1 })
        QuitFlow.holdCurrentQuitEvent()
        hold.release()
        await waitUntilSettled(store)
        if deliverBeforeNextPoll {
            try #require(pollsAfterRejection == 0 && QuitFlow.isUnderWay && store.isLocalQuitPending && replies.answers.isEmpty)
            queued[0]()
            #expect(fixture.terminations == 0 && !QuitFlow.isUnderWay)
            first.cancel() // Wake the suspended poll after the callback completed.
        }
        #expect(await first.value == .remoteWriteNeedsAttention && pollsAfterRejection <= 1)
        try #require(!store.isLocalQuitPending && !QuitFlow.isUnderWay)
        #expect(replies.answers == [.init(1, -128), .init(2, -128)])

        var replacement = environment
        replacement.now = { .now }
        replacement.poll = .milliseconds(20)
        QuitFlow.holdCurrentQuitEvent()
        let second = Task { await QuitFlow.run(.appleEvent, environment: replacement) }
        try #require(await waitUntil("fresh request queued") { queued.count == 2 })
        queued[0]()
        #expect(fixture.terminations == 0 && store.isLocalQuitPending && replies.answers.count == 2)
        queued[1]()
        #expect(await second.value == .terminateCalled)
        #expect(deferred.isEmpty)
        #expect(fixture.terminations == 1 && replies.answers == [.init(1, -128), .init(2, -128), .init(3, 0)])
    }

    enum DelegateHandoff: CaseIterable { case closed, hidden, hiddenThenClosed, recoveryFetch, recoverySettled, rejectionAndFailedSnapshot }

    @Test(.timeLimit(.minutes(10)), arguments: DelegateHandoff.allCases)
    func delegateCancelsForTheOriginalOwnerAfterTerminationDelivery(_ handoff: DelegateHandoff) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        defer { AppModel.windows.endAppTermination() }
        let prior = QuitGuard.environment
        var alerts: [String] = []
        var deferred: [Bool] = []
        QuitGuard.environment = .init(present: { alert, _, _ in alerts.append(alert.informativeText) },
                                      reply: { deferred.append($0) })
        defer { QuitGuard.environment = prior }
        let other = try fixture.makeRepo("other")
        try other.commit("a", "other", "other")
        let (otherStore, _) = await fixture.attach(other)
        let repo = try fixture.makeRepo("originating-repository")
        try HiddenWindowTests.refusingRemote(repo)
        let (store, backend) = await fixture.attach(repo)
        let push = backend.hold(.push)
        let recovery = backend.hold(.fetch)
        store.push()
        try #require(await waitUntil("push started") { push.waiting })
        if handoff == .hidden || handoff == .hiddenThenClosed { fixture.registry.registry.hide(store) }
        fixture.answerAppKit = {} // AppKit received terminate; it will ask the delegate below.
        var environment = fixture.environment
        environment.now = { .now }
        environment.bound = .seconds(60)
        let attempt = Task { await QuitFlow.run(.menu, environment: environment) }
        try #require(await waitUntil("AppKit received the request") { fixture.terminations == 1 })
        if handoff == .closed { fixture.registry.registry.windowClosed(store) }
        let recovering = handoff == .recoveryFetch || handoff == .recoverySettled
        if recovering { store.cancelRemoteActivity() }
        if handoff == .rejectionAndFailedSnapshot {
            backend.fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: "post-push verification failed"))
        }
        push.release()
        if recovering {
            try #require(await waitUntil("quiet verification fetch entered the successor lane") { recovery.waiting })
            backend.fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: "recovery snapshot unavailable"))
            if handoff == .recoverySettled {
                recovery.release()
                await waitUntilSettled(store)
            }
        } else {
            await waitUntilSettled(store)
        }
        let detail = try #require(store.lastLaneMessageToRead)
        if handoff == .hidden || handoff == .hiddenThenClosed {
            try #require(await waitUntil("hidden ending reported the push") { !fixture.windows.alerts.isEmpty })
            #expect(fixture.windows.alerts == ["originating-repository: \(detail)"])
            if handoff == .hiddenThenClosed { fixture.windows.answer?(.close) }
        }
        if handoff == .closed || handoff == .hiddenThenClosed {
            try #require(await waitUntil("owner left the registry") { !fixture.registry.registry.stores.contains { $0 === store } })
            store.noteLaneMessageToRead("A later unrelated message")
        }
        #expect(QuitFlow.isUnderWay && otherStore.isLocalQuitPending)
        let decision = QuitFlow.applicationShouldTerminate(environment: fixture.environment)
        #expect(decision == .terminateCancel)
        #expect(deferred.isEmpty && !QuitFlow.isUnderWay && !otherStore.isLocalQuitPending)
        if handoff == .rejectionAndFailedSnapshot {
            #expect(detail.contains("refused by the test") && detail.contains("post-push verification failed"))
            #expect(store.lastError?.contains("refused by the test") == true && store.lastError != detail)
        }
        if handoff == .closed {
            #expect(alerts.count == 1 && alerts.first?.contains("originating-repository") == true && alerts.first?.contains(detail) == true)
        } else if recovering || handoff == .rejectionAndFailedSnapshot {
            #expect(alerts == ["originating-repository: \(detail)"])
        } else {
            #expect(alerts.isEmpty)
        }
        if handoff == .recoveryFetch { #expect(store.remoteActivity?.kind == .fetch && store.lastError == detail) }
        recovery.release()
        await waitUntilSettled(store)
        if recovering {
            #expect(detail.contains("may or may not have been updated"))
            #expect(store.lastError?.contains("recovery snapshot unavailable") == true)
        }
        if decision == .terminateLater {
            await waitUntil("previously deferred AppKit decision finished") { !deferred.isEmpty }
        }
        _ = await attempt.value
    }
}

extension QuitFlowTests.LocalQuitFlowTests {
    @Test(.timeLimit(.minutes(10)), arguments: [false, true], [false, true])
    func publishedBranchWithUnsetUpstreamKeepsItsWarning(actionableNotice: Bool, failedSnapshot: Bool) async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let repo = try fixture.makeRepo("publishing")
        try HeldTransport.remoteOneCommitBehind(repo)
        try repo.git("switch", "-c", "topic")
        let (store, backend) = await fixture.attach(repo)
        let recovery = Notice(text: "Open the added worktree", actions: [.openWorktree(repo.url.path)])
        if actionableNotice { store.show(recovery) }
        let push = backend.hold(.push)
        store.push()
        try #require(await waitUntil("publish reached the backend") { push.waiting })
        // The server accepts topic, but git cannot write branch.topic.merge locally.
        try Data().write(to: repo.url.appending(path: ".git/config.lock"))
        if failedSnapshot {
            backend.fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: "publish snapshot unavailable"))
        }
        let prior = QuitGuard.environment
        var alerts: [String] = []
        QuitGuard.environment = .init(present: { alert, _, _ in alerts.append(alert.informativeText) },
                                      reply: { _ in Issue.record("Unexpected deferred reply") })
        defer { QuitGuard.environment = prior }
        var environment = fixture.environment
        environment.now = { .now }
        environment.bound = .seconds(60)
        fixture.answerAppKit = {}
        let attempt = Task { await QuitFlow.run(.menu, environment: environment) }
        try #require(await waitUntil("AppKit received terminate") { fixture.terminations == 1 })
        push.release()
        await waitUntilSettled(store)
        let detail = try #require(store.lastLaneMessageToRead)
        #expect(detail.localizedCaseInsensitiveContains("upstream"))
        let head = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .newlines)
        #expect(try repo.git("ls-remote", "origin", "refs/heads/topic").hasPrefix(head))
        let published = try #require(actionableNotice ? store.notice : store.stickyNotice)
        if failedSnapshot {
            let verification = try #require(store.lastError)
            #expect(verification.contains("publish snapshot unavailable"))
            #expect(detail == published.text + "\n" + verification)
        } else {
            #expect(detail == published.text)
        }
        #expect(QuitFlow.applicationShouldTerminate(environment: environment) == .terminateCancel)
        if actionableNotice {
            store.dismissNotice() // After the transient warning fades, the alert still carries the result.
            #expect(store.stickyNotice == recovery && alerts == ["publishing: \(detail)"])
        } else {
            #expect(store.stickyNotice == published && alerts.isEmpty)
        }
        _ = await attempt.value
    }

    @Test(.timeLimit(.minutes(10))) func unansweredDeliveryReportsBothRemovedWritersAtExpiry() async throws {
        let fixture = WaitFixture()
        defer { await fixture.finish() }
        let (replies, restore) = QuitFlowTests.RecordingReplies.install()
        defer { restore() }
        let prior = QuitGuard.environment
        var alerts: [String] = []
        QuitGuard.environment = .init(present: { alert, _, _ in alerts.append(alert.informativeText) },
                                      reply: { _ in Issue.record("Unexpected deferred reply") })
        defer { QuitGuard.environment = prior }
        var writers: [(String, RepositoryStore, StuckCall)] = []
        for name in ["first", "second"] {
            let repo = try fixture.makeRepo(name)
            try HiddenWindowTests.refusingRemote(repo)
            let origin = try repo.git("remote", "get-url", "origin").trimmingCharacters(in: .newlines)
            let hook = URL(fileURLWithPath: origin).appending(path: "hooks/pre-receive")
            try Data("#!/bin/sh\necho 'Refused by \(name)' >&2\nexit 1\n".utf8).write(to: hook)
            let (store, backend) = await fixture.attach(repo)
            let push = backend.hold(.push)
            store.push()
            try #require(await waitUntil("writer entered Git") { push.waiting })
            writers.append((name, store, push))
        }
        var environment = fixture.environment
        let bound = Duration.seconds(60)
        let expired = Recorded(false)
        var deliver: (() -> Void)?
        environment.now = { .now + (expired.value ? bound : .zero) }
        environment.bound = bound
        environment.scheduleTermination = { deliver = $0; $0() }
        fixture.answerAppKit = {}
        QuitFlow.holdCurrentQuitEvent()
        let attempt = Task { await QuitFlow.run(.appleEvent, environment: environment) }
        try #require(await waitUntil("terminate delivered without a delegate decision") { fixture.terminations == 1 })
        var reports: [String] = []
        var details: [String] = []
        for (name, store, push) in writers {
            fixture.registry.registry.windowClosed(store)
            push.release()
            try #require(await waitUntil("writer removed") { !fixture.registry.registry.stores.contains { $0 === store } })
            let detail = try #require(store.lastLaneMessageToRead)
            #expect(detail.contains("Refused by \(name)"))
            details.append(detail)
            reports.append(RemoteWording.quitCalledOffInClosedWindow(repository: name, told: detail))
        }
        try #require(Set(details).count == 2 && replies.answers.isEmpty && QuitFlow.isUnderWay)
        expired.set(true)
        #expect(await attempt.value == .remoteWriteNeedsAttention)
        #expect(alerts == [reports.joined(separator: "\n\n")])
        deliver?()
        #expect(fixture.terminations == 1 && replies.answers == [.init(1, -128)])
        #expect(!QuitFlow.isUnderWay && writers.allSatisfy { !$0.1.isLocalQuitPending })
    }
}
