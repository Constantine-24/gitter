import AppKit
import Foundation
import GitCore
import GitCoreTestSupport
import Testing

@testable import Gitter

/// Task 7, never lose a draft: every action of Gitter's own that would write over or remove a file
/// whose draft has changes asks first, and Cancel does nothing at all (Ruling 35); Done asks before
/// it drops read-only drafts with changes (Ruling 36); closing a window asks for that window's
/// drafts, a hidden window's final close too. On real git, through the store; the window side is
/// recorded (`HiddenWindowRecorder`). The quit's question is `QuitFlowTests.QuitDraftTests`.
@MainActor @Suite(.leavesTheRealDefaultsAlone) struct ResolverDraftGuardTests {
    typealias Fixture = ResolverStoreTests

    /// `path`'s draft with a change in it (Take Ours on its first conflict), focus mode opened on
    /// it first if it is not up.
    static func changedDraft(
        _ store: RepositoryStore, _ path: String = "a.txt", sourceLocation: SourceLocation = #_sourceLocation
    ) async -> ResolverDraft? {
        if store.resolverFocus == nil {
            _ = await Fixture.openDraft(store, path, sourceLocation: sourceLocation)
        } else {
            store.focusResolverFile(path)
            await waitUntil("\(path)'s draft", sourceLocation: sourceLocation) { store.resolverDrafts[path] != nil }
        }
        store.resolverTake(.ours)
        #expect(store.resolverDrafts[path]?.hasUserChanges == true, sourceLocation: sourceLocation)
        return store.resolverDrafts[path]
    }

    static func question(_ paths: [String], _ purpose: DraftQuestion.Purpose = .action) -> DraftQuestion {
        DraftQuestion(paths: paths, purpose: purpose)
    }

    static func asked(_ store: RepositoryStore) -> DraftQuestion? {
        if case .discardDrafts(let question) = store.activeSheet { question } else { nil }
    }

    /// A cherry-pick of `topic` onto `main`, stopped with two conflicts in each of `a.txt` and
    /// `b.txt`: Skip is offered.
    static func stoppedPick() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        try repo.write("a.txt", Fixture.base)
        try repo.write("b.txt", Fixture.base)
        try repo.git("add", ".")
        try repo.git("commit", "-m", "base")
        try repo.git("switch", "-c", "topic")
        try repo.write("a.txt", Fixture.theirs)
        try repo.write("b.txt", Fixture.theirs)
        try repo.git("commit", "-qam", "topic")
        try repo.git("switch", "-q", "main")
        try repo.write("a.txt", Fixture.ours)
        try repo.write("b.txt", Fixture.ours)
        try repo.git("commit", "-qam", "main")
        try repo.gitExpectingFailure("cherry-pick", "topic")
        return repo
    }

    // MARK: - Discard questions

    /// Discard Changes in the Result's menu asks first when the draft has changes, with the
    /// drafts' own question; Cancel keeps it, Discard drops it and reads the file again. A
    /// pristine draft does not ask.
    @Test(.timeLimit(.minutes(10))) func discardChangesAsksWhenTheDraftHasChanges() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let draft = try #require(await Self.changedDraft(store))

        store.requestDiscardDraft("a.txt")
        try #require(Self.asked(store) == Self.question(["a.txt"]))
        #expect(store.resolverDrafts["a.txt"] == draft)
        store.cancelDiscardDrafts()
        #expect(store.activeSheet == nil)
        #expect(store.resolverDrafts["a.txt"] == draft)

        store.requestDiscardDraft("a.txt")
        store.confirmDiscardDrafts(Self.question(["a.txt"]))
        await waitUntil("a's draft read again") { store.resolverDrafts["a.txt"]?.hasUserChanges == false }
        #expect(store.activeSheet == nil)

        // Pristine: nothing asked; it goes and is read again.
        store.requestDiscardDraft("a.txt")
        #expect(store.activeSheet == nil)
        await waitUntilIdle(store)
        await waitUntil("a's draft") { store.resolverDrafts["a.txt"] != nil }
        #expect(store.resolverDrafts["a.txt"]?.hasUserChanges == false)
    }

    /// Mark Resolved over a draft with changes asks first, naming the file; Cancel reads, writes
    /// and drops nothing. Discard Changes runs Mark Resolved as ever — the file on disk still has
    /// its markers, so its own question comes — and the draft is kept until the write goes ahead
    /// (Ruling 39): Cancel on the markers question keeps it and stages nothing; its confirm
    /// stages the file, and the draft goes, not left detached under an "outside" label.
    @Test(.timeLimit(.minutes(10))) func markResolvedAsksWhenADraftHasChanges() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        let draft = try #require(await Self.changedDraft(store))
        let bytes = try Fixture.file(repo, "a.txt")

        store.markSelectedResolved()
        try #require(Self.asked(store) == Self.question(["a.txt"]))
        #expect(ConflictWording.draftQuestionTitle(Self.question(["a.txt"])) == "Discard your changes to \"a.txt\"?")
        #expect(ConflictWording.draftQuestionButton(Self.question(["a.txt"])) == "Discard Changes")

        store.cancelDiscardDrafts()
        await waitUntilIdle(store)
        #expect(store.activeSheet == nil)
        #expect(store.resolverDrafts["a.txt"] == draft, "the draft, its document and its undo history as they were")
        #expect(!backend.calls.contains(.markResolved))
        #expect(try Fixture.file(repo, "a.txt") == bytes)
        #expect(try Fixture.isUnmerged(repo, "a.txt"))

        func discardThenMarkersQuestion() async throws -> ConflictSnapshot {
            store.markSelectedResolved()
            store.confirmDiscardDrafts(Self.question(["a.txt"]))
            await waitUntil("the markers question") {
                if case .markResolved = store.activeSheet { true } else { false }
            }
            await waitUntilIdle(store)
            guard case .markResolved(let snapshot, _) = store.activeSheet else { throw CancellationError() }
            return snapshot
        }
        _ = try await discardThenMarkersQuestion()
        #expect(backend.calls.contains(.markResolved))
        #expect(store.resolverDrafts["a.txt"] == draft, "kept while the markers question is up")
        store.activeSheet = nil
        await waitUntilIdle(store)
        #expect(store.resolverDrafts["a.txt"] == draft, "Cancel on the markers question keeps the draft")
        #expect(try Fixture.isUnmerged(repo, "a.txt"), "nothing staged")
        #expect(try Fixture.file(repo, "a.txt") == bytes)

        store.confirmMarkResolved(try await discardThenMarkersQuestion())
        await waitUntil("a.txt staged") { (try? Fixture.isUnmerged(repo, "a.txt")) == false }
        await waitUntilIdle(store)
        #expect(store.resolverDrafts["a.txt"] == nil)
        #expect(store.resolverDrafts.values.allSatisfy { $0.detached == nil }, "no draft left under an outside label")
    }

    /// Discard, then Cancel on the Replace sheet a whole-file take raises (the file was changed in
    /// a terminal) keeps the draft; Discard and the Replace sheet's confirm take the file, and the
    /// draft goes.
    @Test(.timeLimit(.minutes(10))) func aCancelledReplaceSheetAfterDiscardKeepsTheDraft() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        _ = try #require(await Self.changedDraft(store))
        try repo.write("a.txt", "changed in a terminal\n")
        await store.refresh()
        await waitUntilIdle(store)
        await waitUntil("the edited file read") { store.selectedConflict?.matchesGitsConflict == false }
        let draft = try #require(store.resolverDrafts["a.txt"])
        #expect(draft.detached == .changedOutside && draft.hasUserChanges)

        func discardThenReplaceSheet() async throws -> (ConflictSnapshot, PendingResolution) {
            store.takeSide(.theirs)
            try #require(Self.asked(store) == Self.question(["a.txt"]))
            store.confirmDiscardDrafts(Self.question(["a.txt"]))
            await waitUntil("the Replace sheet") {
                if case .replaceHandEdited = store.activeSheet { true } else { false }
            }
            await waitUntilIdle(store)
            guard case .replaceHandEdited(let snapshot, let pending) = store.activeSheet else { throw CancellationError() }
            return (snapshot, pending)
        }
        _ = try await discardThenReplaceSheet()
        store.activeSheet = nil
        await waitUntilIdle(store)
        #expect(store.resolverDrafts["a.txt"] == draft, "Cancel on the Replace sheet keeps the draft")
        #expect(try Fixture.file(repo, "a.txt") == Data("changed in a terminal\n".utf8))
        #expect(try Fixture.isUnmerged(repo, "a.txt"))

        let (snapshot, pending) = try await discardThenReplaceSheet()
        store.confirmReplaceHandEdited(snapshot, pending)
        await waitUntil("a.txt taken") { (try? Fixture.isUnmerged(repo, "a.txt")) == false }
        await waitUntilIdle(store)
        #expect(try Fixture.file(repo, "a.txt") == Data(Fixture.theirs.utf8))
        #expect(store.resolverDrafts["a.txt"] == nil)
    }

    /// After Discard, a write that is refused or fails keeps the draft: a Take for N Files whose
    /// file changed after its sheet (that file refused, the other taken), and a Skip that fails.
    @Test(.timeLimit(.minutes(10))) func aRefusedSkipOrTakeAfterDiscardKeepsTheDraft() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        _ = try #require(await Self.changedDraft(store, "a.txt"))
        _ = try #require(await Self.changedDraft(store, "b.txt"))
        let aDraft = try #require(store.resolverDrafts["a.txt"])

        store.takeSideForFiles(["a.txt", "b.txt"], .ours)
        await waitUntil("the Take sheet") {
            if case .takeForFiles = store.activeSheet { true } else { store.resolverFiles.isEmpty }
        }
        guard case .takeForFiles(let plan) = store.activeSheet else { throw CancellationError() }
        // After the sheet read it: the take of a.txt is refused as changed since shown.
        try repo.write("a.txt", "changed in a terminal\n")
        store.confirmTakeForFiles(plan)
        try #require(Self.asked(store) == Self.question(["a.txt", "b.txt"]))
        store.confirmDiscardDrafts(Self.question(["a.txt", "b.txt"]))
        await waitUntil("b.txt taken") { (try? Fixture.isUnmerged(repo, "b.txt")) == false }
        await waitUntilIdle(store)
        #expect(store.lastError != nil, "a.txt's refusal is the banner")
        #expect(try Fixture.isUnmerged(repo, "a.txt"))
        #expect(store.resolverDrafts["a.txt"]?.document == aDraft.document, "the refused file's draft is kept")
        #expect(store.resolverDrafts["a.txt"]?.hasUserChanges == true)
        #expect(store.resolverDrafts["b.txt"] == nil)

        // Skip, failing.
        let pick = try Self.stoppedPick()
        defer { pick.remove() }
        let backend = TestBackend()
        let (other, otherCleanup) = await openedTestStore(pick, backend: backend)
        defer { otherCleanup() }
        let draft = try #require(await Self.changedDraft(other))
        other.requestSkip()
        await waitUntil("the Skip sheet") {
            if case .skip = other.activeSheet { true } else { other.operationInProgress == nil }
        }
        guard case .skip(_, let current, _) = other.activeSheet else { throw CancellationError() }
        backend.fail(.skip, with: SkipFailed())
        other.confirmSkip(stoppedAt: current.sha)
        try #require(Self.asked(other) == Self.question(["a.txt"]))
        other.confirmDiscardDrafts(Self.question(["a.txt"]))
        await waitUntil("the failure") { other.lastError != nil }
        await waitUntilIdle(other)
        #expect(other.operationInProgress == .cherryPick)
        #expect(other.resolverDrafts["a.txt"] == draft, "a failed skip keeps the draft")
    }

    struct SkipFailed: Error, LocalizedError {
        var errorDescription: String? { "the test made the skip fail" }
    }

    /// A pristine draft never asks: Mark Resolved and the row's stage button go straight to the
    /// write (here its markers question).
    @Test(.timeLimit(.minutes(10))) func aPristineDraftNeverAsks() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        let draft = try #require(await Fixture.openDraft(store))
        #expect(!draft.hasUserChanges)

        store.markSelectedResolved()
        #expect(Self.asked(store) == nil)
        await waitUntil("the markers question") {
            if case .markResolved = store.activeSheet { true } else { false }
        }
        #expect(backend.calls.filter { $0 == .markResolved }.count == 1)
        store.activeSheet = nil
        await waitUntilIdle(store)

        let row = try #require(store.snapshot?.status.files.first { $0.path == "a.txt" })
        store.stage(row)
        #expect(Self.asked(store) == nil)
        await waitUntil("the markers question again") {
            if case .markResolved = store.activeSheet { true } else { false }
        }
        #expect(backend.calls.filter { $0 == .markResolved }.count == 2)
    }

    /// The row's stage button (Space, the + button) and a whole-file Take over a draft with
    /// changes ask too; Discard Changes then takes the file, and its draft is gone.
    @Test(.timeLimit(.minutes(10))) func theStageButtonAndAWholeFileTakeAsk() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        let draft = try #require(await Self.changedDraft(store))

        let row = try #require(store.snapshot?.status.files.first { $0.path == "a.txt" })
        store.stage(row)
        #expect(Self.asked(store) == Self.question(["a.txt"]))
        store.cancelDiscardDrafts()

        store.takeSide(.theirs)
        #expect(Self.asked(store) == Self.question(["a.txt"]))
        store.cancelDiscardDrafts()
        await waitUntilIdle(store)
        #expect(store.resolverDrafts["a.txt"] == draft)
        #expect(!backend.calls.contains(.markResolved) && !backend.calls.contains(.take))
        #expect(try Fixture.isUnmerged(repo, "a.txt"))

        store.takeSide(.theirs)
        store.confirmDiscardDrafts(Self.question(["a.txt"]))
        await waitUntil("a.txt taken") { (try? Fixture.isUnmerged(repo, "a.txt")) == false }
        await waitUntilIdle(store)
        #expect(try Fixture.file(repo, "a.txt") == Data(Fixture.theirs.utf8))
        #expect(store.resolverDrafts["a.txt"] == nil)
    }

    /// Skip asks after its own sheet, about every draft with changes (the stop's files all go
    /// back), and Cancel skips nothing; Discard Changes skips, leaving no draft kept as "outside".
    /// Abort's question is its own sheet, which names the files with drafts (the line read from
    /// `changedDraftPaths`); its Cancel keeps them, and the abort drops them rather than keeping
    /// them as ended outside.
    @Test(.timeLimit(.minutes(10))) func skipAndAbortAsk() async throws {
        let pick = try Self.stoppedPick()
        defer { pick.remove() }
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(pick, backend: backend)
        defer { cleanup() }
        #expect(store.operationInProgress == .cherryPick)
        let draft = try #require(await Self.changedDraft(store))

        func skipSheet() async throws -> String {
            store.requestSkip()
            await waitUntil("the Skip sheet") {
                if case .skip = store.activeSheet { true } else { store.operationInProgress == nil }
            }
            guard case .skip(_, let current, _) = store.activeSheet else { throw CancellationError() }
            return current.sha
        }
        store.confirmSkip(stoppedAt: try await skipSheet())
        try #require(Self.asked(store) == Self.question(["a.txt"]))
        store.cancelDiscardDrafts()
        await waitUntilIdle(store)
        #expect(!backend.calls.contains(.skip))
        #expect(store.operationInProgress == .cherryPick)
        #expect(store.resolverDrafts["a.txt"] == draft)

        store.confirmSkip(stoppedAt: try await skipSheet())
        store.confirmDiscardDrafts(Self.question(["a.txt"]))
        await waitUntil("the skip") { store.operationInProgress == nil }
        await waitUntilIdle(store)
        #expect(backend.calls.contains(.skip))
        #expect(store.resolverDrafts.isEmpty, "none kept as ended outside")
        #expect(store.notice?.text != ConflictWording.operationEndedOutside(.cherryPick))

        // Abort.
        let merge = try Fixture.stoppedMerge()
        defer { merge.remove() }
        let mergeBackend = TestBackend()
        let (other, otherCleanup) = await openedTestStore(merge, backend: mergeBackend)
        defer { otherCleanup() }
        let mergeDraft = try #require(await Self.changedDraft(other))
        other.requestAbort()
        #expect(other.activeSheet == .abort(.merge))
        #expect(other.changedDraftPaths == ["a.txt"])
        #expect(
            ConflictWording.abortDrafts(other.changedDraftPaths)
                == "Your changes to \"a.txt\" in Resolve Conflicts are discarded too.")
        other.activeSheet = nil
        await waitUntilIdle(other)
        #expect(!mergeBackend.calls.contains(.abort))
        #expect(other.operationInProgress == .merge)
        #expect(other.resolverDrafts["a.txt"] == mergeDraft)

        other.requestAbort()
        other.confirmAbort(.merge)
        await waitUntil("the abort") { other.operationInProgress == nil }
        await waitUntilIdle(other)
        #expect(other.resolverDrafts.isEmpty, "dropped, not kept as ended")
        #expect(other.resolverFocus == nil)
    }

    /// Take for N Files asks once, after its sheet, listing every file with a changed draft;
    /// Cancel takes nothing, Discard Changes takes every file.
    @Test(.timeLimit(.minutes(10))) func takeForFilesAsksOnceListingDrafts() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        _ = try #require(await Self.changedDraft(store, "a.txt"))
        _ = try #require(await Self.changedDraft(store, "b.txt"))
        let drafts = store.resolverDrafts

        func takeSheet() async throws -> TakeForFilesPlan {
            store.takeSideForFiles(["a.txt", "b.txt"], .ours)
            await waitUntil("the Take sheet") {
                if case .takeForFiles = store.activeSheet { true } else { store.resolverFiles.isEmpty }
            }
            guard case .takeForFiles(let plan) = store.activeSheet else { throw CancellationError() }
            return plan
        }
        store.confirmTakeForFiles(try await takeSheet())
        let both = Self.question(["a.txt", "b.txt"])
        try #require(Self.asked(store) == both)
        #expect(ConflictWording.draftQuestionTitle(both) == "Discard your changes to \"a.txt\" and \"b.txt\"?")
        #expect(ConflictWording.draftQuestionButton(both) == "Discard Changes")
        store.cancelDiscardDrafts()
        await waitUntilIdle(store)
        #expect(!backend.calls.contains(.take))
        #expect(store.resolverDrafts == drafts)
        #expect(try Fixture.isUnmerged(repo, "a.txt") && Fixture.isUnmerged(repo, "b.txt"))

        store.confirmTakeForFiles(try await takeSheet())
        store.confirmDiscardDrafts(both)
        await waitUntil("both taken") { store.resolverFiles.isEmpty }
        await waitUntilIdle(store)
        #expect(backend.calls.filter { $0 == .take }.count == 2)
        #expect(store.resolverDrafts.isEmpty)
        #expect(try !Fixture.isUnmerged(repo, "a.txt") && !Fixture.isUnmerged(repo, "b.txt"))
    }

    /// Opening another repository (a worktree) in this window asks about its drafts; Cancel keeps
    /// the repository and the drafts, Discard Changes opens it.
    @Test(.timeLimit(.minutes(10))) func openingAnotherRepositoryHereAsks() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let other = try ScratchRepo("other")
        defer { other.remove() }
        try other.commit("a.txt", "one\n", "first")
        let test = TestRegistry()
        defer { test.remove() }
        let store = await test.opened(repo)
        let draft = try #require(await Self.changedDraft(store))

        #expect(test.registry.open(other.url, kind: .worktreeHere, front: store) == .useFront(store))
        try #require(Self.asked(store) == Self.question(["a.txt"]))
        store.cancelDiscardDrafts()
        #expect(store.root.map(RepositoryWindow.init(url:)) == RepositoryWindow(url: repo.url))
        #expect(store.resolverDrafts["a.txt"] == draft)

        test.registry.open(other.url, kind: .worktreeHere, front: store)
        store.confirmDiscardDrafts(Self.question(["a.txt"]))
        await waitUntil("the other repository") {
            store.root.map(RepositoryWindow.init(url:)) == RepositoryWindow(url: other.url)
        }
        #expect(store.resolverDrafts.isEmpty)
    }

    /// An open in this window that `open` would refuse (here a folder that is not a repository)
    /// asks nothing and drops nothing: the refusal is the banner, the drafts stay.
    @Test(.timeLimit(.minutes(10))) func anOpenThatWouldBeRefusedAsksNothingAndKeepsTheDrafts() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "not-a-repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let test = TestRegistry()
        defer { test.remove() }
        let store = await test.opened(repo)
        let draft = try #require(await Self.changedDraft(store))

        #expect(test.registry.open(folder, kind: .worktreeHere, front: store) == .useFront(store))
        #expect(Self.asked(store) == nil)
        #expect(store.activeSheet == nil)
        #expect(store.lastError == RepositoryStore.notARepository(folder))
        #expect(store.root.map(RepositoryWindow.init(url:)) == RepositoryWindow(url: repo.url))
        #expect(store.resolverDrafts["a.txt"] == draft)
    }

    // MARK: - Done (Ruling 36)

    /// Done asks before it drops an edited read-only draft: one names its file (Discard
    /// Changes), several are counted (Discard and Close). Cancel keeps focus mode and the draft.
    @Test(.timeLimit(.minutes(10))) func doneAsksBeforeDroppingAnEditedReadOnlyDraft() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        _ = try #require(await Self.changedDraft(store, "a.txt"))
        _ = try #require(await Self.changedDraft(store, "b.txt"))
        try repo.git("add", "a.txt")
        await store.refresh()
        await waitUntilIdle(store)
        #expect(store.resolverDrafts["a.txt"]?.detached == .resolvedOutside)
        let drafts = store.resolverDrafts

        store.requestCloseResolver()
        let one = Self.question(["a.txt"], .done)
        #expect(Self.asked(store) == one)
        #expect(ConflictWording.draftQuestionTitle(one) == "Discard your changes to \"a.txt\"?")
        #expect(ConflictWording.draftQuestionButton(one) == "Discard Changes")
        store.cancelDiscardDrafts()
        #expect(store.resolverFocus != nil)
        #expect(store.resolverDrafts == drafts)

        try repo.git("add", "b.txt")
        await store.refresh()
        await waitUntilIdle(store)
        store.requestCloseResolver()
        let two = Self.question(["a.txt", "b.txt"], .done)
        #expect(Self.asked(store) == two)
        #expect(
            ConflictWording.draftQuestionTitle(two)
                == "You have changes in 2 conflicted files that aren't saved. Close anyway?")
        #expect(ConflictWording.draftQuestionButton(two) == "Discard and Close")
        store.confirmDiscardDrafts(two)
        #expect(store.resolverFocus == nil)
        #expect(store.resolverDrafts.isEmpty)
    }

    /// A pristine read-only draft goes at Done without a question, and an edited draft changed
    /// outside is kept (Ruling 25), asking nothing either.
    @Test(.timeLimit(.minutes(10))) func doneDropsPristineReadOnlyDraftsSilently() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        _ = try #require(await Fixture.openDraft(store, "a.txt"))
        _ = try #require(await Self.changedDraft(store, "b.txt"))
        try repo.git("add", "a.txt")
        try repo.write("b.txt", "changed in a terminal\n")
        await store.refresh()
        await waitUntilIdle(store)
        #expect(store.resolverDrafts["a.txt"]?.detached == .resolvedOutside)
        #expect(store.resolverDrafts["b.txt"]?.detached == .changedOutside)

        store.requestCloseResolver()
        #expect(store.activeSheet == nil)
        #expect(store.resolverFocus == nil)
        #expect(store.resolverDrafts.keys.sorted() == ["b.txt"])
    }

    // MARK: - Closing

    /// A window's close asks about its own store's drafts only, counted; Cancel keeps the window
    /// and every draft, Discard and Close closes it. The other window is not asked or touched.
    @Test(.timeLimit(.minutes(10))) func closeAsksForThisWindowsDraftsOnly() async throws {
        let first = try Fixture.stoppedMerge()
        defer { first.remove() }
        let second = try Fixture.stoppedMerge()
        defer { second.remove() }
        let recorder = HiddenWindowRecorder()
        let test = TestRegistry(hiddenWindows: recorder.environment)
        defer { test.remove() }
        let a = await test.opened(first)
        let b = await test.opened(second)
        _ = try #require(await Self.changedDraft(a, "a.txt"))
        _ = try #require(await Self.changedDraft(a, "b.txt"))
        _ = try #require(await Self.changedDraft(b, "a.txt"))
        let aDrafts = a.resolverDrafts
        let bDrafts = b.resolverDrafts
        let windowA = HiddenWindowTests.window()
        let windowB = HiddenWindowTests.window()
        test.registry.attach(windowA, to: a)
        test.registry.attach(windowB, to: b)

        #expect(windowA.delegate?.windowShouldClose?(windowA) == false)
        #expect(recorder.closeQuestions.map(\.count) == [2])
        #expect(recorder.closeQuestions.first?.window === windowA)
        let cancel = try #require(recorder.closeAnswer)
        cancel(false)
        #expect(!a.isClosed)
        #expect(a.resolverDrafts == aDrafts)

        #expect(windowA.delegate?.windowShouldClose?(windowA) == false)
        let discard = try #require(recorder.closeAnswer)
        discard(true)
        #expect(a.isClosed)
        #expect(a.resolverDrafts.isEmpty)
        #expect(recorder.closeQuestions.map(\.count) == [2, 2], "asked about A's window only")
        #expect(!b.isClosed)
        #expect(b.resolverDrafts == bDrafts)
        #expect(b.activeSheet == nil)
    }

    /// A window hidden while it works asks nothing as it hides; its final close, once the work has
    /// ended, asks app-modally. Cancel brings it back with its draft; Discard and Close, the next
    /// time, closes it for real.
    @Test(.timeLimit(.minutes(10))) func aHiddenWindowsFinalCloseAsks() async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let recorder = HiddenWindowRecorder()
        let events = RecordingEventLog()
        let test = TestRegistry(hiddenWindows: recorder.environment, eventLog: events.eventLog)
        defer { test.remove() }
        let (store, backend, window) = await HiddenWindowTests.attachedStore(repo, in: test)
        defer { await releaseAndSettle([backend], [store]) }
        let draft = try #require(await Self.changedDraft(store))

        /// A stage of a new untracked file, held, with the window closed under it: hidden.
        func hideWhileStaging(_ path: String) async throws -> StuckCall {
            try repo.write(path, "new\n")
            await store.refresh()
            await waitUntilIdle(store)
            let row = try #require(store.snapshot?.status.files.first { $0.path == path })
            let gate = backend.hold(.stage)
            store.stage(row)
            #expect(await waitUntil("the stage parked") { gate.waiting })
            #expect(window.delegate?.windowShouldClose?(window) == false)
            #expect(store.isHidden)
            return gate
        }

        let gate = try await hideWhileStaging("c.txt")
        #expect(recorder.closeQuestions.isEmpty, "a hide asks nothing")
        gate.release()
        await waitUntil("the final close's disposition") {
            !recorder.closeQuestions.isEmpty || !recorder.closed.isEmpty
                || events.lines.contains { $0.hasPrefix("hidden window kept for pending quit:") }
        }
        try #require(recorder.closeQuestions.count == 1)
        #expect(recorder.closeQuestions.first?.window == nil, "app-modal: the window is out of sight")
        #expect(recorder.closeQuestions.first?.count == 1)
        #expect(recorder.closed.isEmpty)

        let cancel = try #require(recorder.closeAnswer)
        cancel(false)
        #expect(recorder.fronted == [window])
        #expect(!store.isHidden)
        #expect(!store.isClosed)
        #expect(store.resolverDrafts["a.txt"] == draft)

        let again = try await hideWhileStaging("d.txt")
        again.release()
        await waitUntil("the second question") { recorder.closeQuestions.count == 2 }
        let discard = try #require(recorder.closeAnswer)
        discard(true)
        #expect(recorder.closed == [window])
        await waitUntilGone(store, from: test.registry)
        #expect(store.isClosed)
        #expect(store.resolverDrafts.isEmpty)
    }

    /// The close question as built: its sentence, Cancel first with Return, then the destructive
    /// Discard and Close — or Discard and Quit for the quit.
    @Test func theCloseQuestionIsBuiltWithCancelAsTheDefault() {
        let alert = HiddenWindowEnvironment.makeCloseQuestion(3)
        #expect(alert.messageText == "You have changes in 3 conflicted files that aren't saved. Close anyway?")
        #expect(alert.buttons.map(\.title) == ["Cancel", "Discard and Close"])
        #expect(alert.buttons.first?.keyEquivalent == "\r")
        #expect(alert.buttons.last?.hasDestructiveAction == true)
        let quit = HiddenWindowEnvironment.makeCloseQuestion(1, discard: ConflictWording.discardAndQuit)
        #expect(quit.messageText == "You have changes in 1 conflicted file that isn't saved. Close anyway?")
        #expect(quit.buttons.map(\.title) == ["Cancel", "Discard and Quit"])
    }
}

// MARK: - Quitting

extension QuitFlowTests {

    /// Task 7: the quit asks about drafts with changes in every window, once, before the
    /// network-lane question, on the same held reply. The questions and the replies are recorded
    /// (`QuitGuard.environment`), so no alert is raised and no reply of true reaches the host.
    /// Nested in `QuitFlowTests` for its `.serialized`: "under way" is the app's one static state.
    @MainActor @Suite(.leavesTheRealDefaultsAlone) struct QuitDraftTests {

        @MainActor final class Questions {
            var titles: [String] = []
            var details: [String] = []
            var buttons: [[String]] = []
            var answers: [@MainActor (NSApplication.ModalResponse) -> Void] = []
            var replies: [Bool] = []
            var onReply: ((Bool) -> Void)?

            var environment: QuitGuard.Environment {
                QuitGuard.Environment(
                    present: { alert, _, answer in
                        self.titles.append(alert.messageText)
                        self.details.append(alert.informativeText)
                        self.buttons.append(alert.buttons.map(\.title))
                        self.answers.append(answer)
                    },
                    reply: { reply in
                        self.replies.append(reply)
                        self.onReply?(reply)
                    })
            }
        }

        private func install() -> (Questions, restore: @MainActor () -> Void) {
            let questions = Questions()
            QuitGuard.environment = questions.environment
            return (
                questions,
                {
                    // Ends whatever quit a test left: under way, terminating, drafts accepted.
                    QuitGuard.calledOff(reply: { _ in })
                    QuitGuard.environment = .live
                }
            )
        }

        @Test(.timeLimit(.minutes(10)), arguments: [false, true])
        func cancelingDeferredQuitKeepsTheHiddenDraftAfterItsTagPush(finishesUnderDraftQuestion: Bool) async throws {
            let pushing = try ScratchRepo("pushing")
            defer { pushing.remove() }
            try HeldTransport.remoteOneCommitBehind(pushing)
            let conflicted = try ResolverStoreTests.stoppedMerge()
            defer { conflicted.remove() }
            let bare = try conflicted.makeBareRemote()
            try conflicted.git("remote", "add", "origin", bare.path)
            try conflicted.git("tag", "review")
            let tip = try conflicted.git("rev-parse", "HEAD").trimmingCharacters(in: .newlines)
            let bytes = try ResolverStoreTests.file(conflicted, "a.txt")
            let windows = HiddenWindowRecorder()
            let events = RecordingEventLog()
            let test = TestRegistry(hiddenWindows: windows.environment, eventLog: events.eventLog)
            defer { test.remove() }
            let (b, pushBackend, windowB) = await HiddenWindowTests.attachedStore(pushing, in: test)
            let (a, tagBackend, windowA) = await HiddenWindowTests.attachedStore(conflicted, in: test)
            defer { await releaseAndSettle([pushBackend, tagBackend], [a, b]) }
            let draft = try #require(await ResolverDraftGuardTests.changedDraft(a))
            let hiddenPath = try #require(a.root?.path)

            let push = pushBackend.hold(.push)
            b.push()
            try #require(await waitUntil("the visible window's push") { push.waiting })
            let activity = try #require(b.remoteActivity)
            let tag = tagBackend.hold(.pushTag)
            a.pushTag("review", to: "origin")
            try #require(await waitUntil("the hidden draft owner's tag push") { tag.waiting })
            try #require(a.activeLocalMutationID == nil && b.activeLocalMutationID == nil)
            #expect(windowA.delegate?.windowShouldClose?(windowA) == false)
            try #require(a.isHidden && !b.isHidden && test.registry.window(of: b) === windowB)

            let (questions, restore) = install()
            defer { restore() }
            let environment = QuitFlow.Environment(
                stores: { test.registry.stores }, sheetsAttached: { false },
                terminate: {}, beep: {}, registry: test.registry)
            #expect(QuitFlow.applicationShouldTerminate(environment: environment) == .terminateLater)
            try #require(questions.buttons == [["Cancel", "Discard and Quit"]])
            let discard = try #require(questions.answers.first)
            if !finishesUnderDraftQuestion {
                discard(.alertSecondButtonReturn)
                try #require(questions.titles.last == RemoteWording.quitDuringWriteTitle(activity))
            }

            tag.release()
            let retained = "hidden window kept for pending quit: \(hiddenPath)"
            try #require(await waitUntil("the hidden tag push's final close disposition") {
                events.lines.contains(retained) || !windows.closed.isEmpty || !windows.closeQuestions.isEmpty
            })
            #expect(try conflicted.git("ls-remote", "origin", "refs/tags/review") == "\(tip)\trefs/tags/review\n")
            #expect(try conflicted.git("--git-dir", bare.path, "rev-parse", "refs/tags/review") == "\(tip)\n")
            #expect(windows.closeQuestions.isEmpty, "Quit already owns the draft question")
            #expect(windows.closed.isEmpty && a.isHidden && !a.isClosed, "the actual hidden-window finalizer kept the window")
            if finishesUnderDraftQuestion {
                discard(.alertSecondButtonReturn)
                try #require(questions.titles.last == RemoteWording.quitDuringWriteTitle(activity))
            }

            let keepOpen = try #require(questions.answers.dropFirst().first)
            keepOpen(.alertThirdButtonReturn)
            #expect(questions.replies == [false])
            #expect(windows.fronted.isEmpty && a.isHidden, "Don't Quit leaves the draft owner hidden")
            #expect(test.registry.open(conflicted.url, kind: .recentOrFinder, front: b) == .front(a))
            #expect(test.registry.window(of: a) === windowA && windows.fronted == [windowA])
            #expect(a.resolverDrafts["a.txt"] == draft)
            #expect(try ResolverStoreTests.file(conflicted, "a.txt") == bytes)
            #expect(!a.isHidden && !a.isClosed && !QuitFlow.isUnderWay)
        }

        enum ReceiptTiming: CaseIterable { case draftAnswer, waitAnswer, duringWait, cancelDraft, dontQuit }

        @Test(.timeLimit(.minutes(10)), arguments: ReceiptTiming.allCases)
        func aDeferredQuitPreservesTheOriginalWriteAndItsVerificationFetch(_ timing: ReceiptTiming) async throws {
            let remote = try ScratchRepo("writing")
            defer { remote.remove() }
            try HeldTransport.remoteOneCommitBehind(remote)
            let conflicted = try ResolverStoreTests.stoppedMerge()
            defer { conflicted.remove() }
            let windows = HiddenWindowRecorder()
            let test = TestRegistry(hiddenWindows: windows.environment)
            defer { test.remove() }
            let (store, backend, window) = await HiddenWindowTests.attachedStore(remote, in: test)
            let draftOwner = await test.opened(conflicted)
            let asksAboutDrafts = timing == .draftAnswer || timing == .cancelDraft
            if asksAboutDrafts { _ = try #require(await ResolverDraftGuardTests.changedDraft(draftOwner)) }
            let drafts = draftOwner.resolverDrafts
            let (events, restoreEvents) = RecordingReplies.install()
            defer { restoreEvents() }
            let (questions, restore) = install()
            defer { restore() }
            defer { await releaseAndSettle([backend], [store, draftOwner]) }
            let push = backend.hold(.push)
            let fetch = backend.hold(.fetch)
            let fetched = Recorded(false)
            let newerError = "verification snapshot unavailable"
            let finishVerificationBeforeAnswer = timing == .cancelDraft
            backend.hook(.fetch, .after) { [weak backend] in
                if finishVerificationBeforeAnswer {
                    backend?.fail(.snapshot, with: GitError.commandFailed(exitCode: 1, stderr: newerError))
                }
                fetched.set(true)
            }
            store.push()
            try #require(await waitUntil("the original push") { push.waiting })
            let original = store.laneToken
            let detail = "Stopped pushing \"main\" to \"origin\". The remote may or may not have been updated; fetching to find out."
            var laneAtReply: RemoteActivity.Kind?
            questions.onReply = { reply in
                events.events.append("reply(\(reply))")
                laneAtReply = store.remoteActivity?.kind
            }
            let environment = QuitFlow.Environment(
                stores: { test.registry.stores }, sheetsAttached: { false },
                terminate: {}, beep: {}, registry: test.registry)
            QuitFlow.holdCurrentQuitEvent()
            #expect(QuitFlow.applicationShouldTerminate(environment: environment) == .terminateLater)
            QuitFlow.holdCurrentQuitEvent()
            let buttons = asksAboutDrafts ? ["Cancel", "Discard and Quit"] : ["Wait", "Stop and Quit", "Don't Quit"]
            try #require(questions.buttons == [buttons])
            let answer = try #require(questions.answers.first)
            let response: NSApplication.ModalResponse = switch timing {
                case .draftAnswer: .alertSecondButtonReturn
                case .dontQuit: .alertThirdButtonReturn
                default: .alertFirstButtonReturn
            }
            if timing == .duringWait { answer(response) }

            store.cancelRemoteActivity()
            push.release()
            if timing == .duringWait {
                try #require(await waitUntil("the deferred Wait reply") { !questions.replies.isEmpty })
            } else {
                try #require(await waitUntil("the verification fetch took over the lane") { fetch.waiting })
                try #require(store.remoteActivity?.kind == .fetch && store.laneToken != original)
                if finishVerificationBeforeAnswer {
                    fetch.release()
                    await waitUntilSettled(store)
                    let banner = try #require(store.lastError)
                    try #require(fetched.value && banner.contains(newerError) && !banner.contains(detail))
                }
                answer(response)
            }
            #expect(questions.replies == [false], "the write's result calls off the deferred Quit")
            #expect(events.events == ["answer(1, -128)", "answer(2, -128)", "reply(false)"])
            #expect(questions.details.dropFirst() == ["writing: \(detail)"])
            if finishVerificationBeforeAnswer {
                #expect(laneAtReply == nil && store.lastError?.contains(newerError) == true)
            } else {
                #expect(laneAtReply == .fetch, "the successor fetch is running by the time AppKit is answered")
                #expect(store.remoteActivity?.kind == .fetch && store.laneToken != original)
                fetch.release()
            }
            #expect(!store.isLocalQuitPending && !QuitFlow.isUnderWay)
            await waitUntilSettled(store)
            #expect(fetched.value, "the successor fetch actually completed its Git call")
            if questions.replies.isEmpty {
                await waitUntil("the baseline's pending read-stop reply") { !questions.replies.isEmpty }
            }
            #expect(questions.replies == [false])
            #expect(events.answers == [.init(1, -128), .init(2, -128)])
            #expect(test.registry.window(of: store) === window)
            #expect(draftOwner.resolverDrafts == drafts && windows.fronted.isEmpty)
        }

        /// Two windows' stores, three files with changes: one question with the sum; Cancel ends
        /// the quit (`quitEnded`, a reply of false) and nothing is discarded or written.
        @Test(.timeLimit(.minutes(10))) func quitAsksOnceForAllWindowsDrafts() async throws {
            let first = try ResolverStoreTests.stoppedMerge()
            defer { first.remove() }
            let second = try ResolverStoreTests.stoppedMerge()
            defer { second.remove() }
            let (a, aCleanup) = await openedTestStore(first)
            defer { aCleanup() }
            let (b, bCleanup) = await openedTestStore(second)
            defer { bCleanup() }
            _ = try #require(await ResolverDraftGuardTests.changedDraft(a, "a.txt"))
            _ = try #require(await ResolverDraftGuardTests.changedDraft(a, "b.txt"))
            _ = try #require(await ResolverDraftGuardTests.changedDraft(b, "a.txt"))
            let drafts = [a.resolverDrafts, b.resolverDrafts]
            let bytes = try ResolverStoreTests.file(first, "a.txt")
            let (questions, restore) = install()
            defer { restore() }

            QuitFlow.delegateWasAsked()
            #expect(QuitGuard.changedDraftCount([a, b]) == 3)
            #expect(QuitGuard.shouldTerminate([a, b]) == .terminateLater)
            #expect(questions.titles == ["You have changes in 3 conflicted files that aren't saved. Close anyway?"])
            #expect(questions.buttons == [["Cancel", "Discard and Quit"]])
            #expect(questions.replies.isEmpty, "held until the answer")
            #expect(QuitFlow.isUnderWay)

            let answer = try #require(questions.answers.first)
            answer(.alertFirstButtonReturn)
            #expect(questions.replies == [false])
            #expect(!QuitFlow.isUnderWay, "the quit ended")
            #expect(questions.titles.count == 1, "asked once")
            #expect([a.resolverDrafts, b.resolverDrafts] == drafts)
            #expect(try ResolverStoreTests.file(first, "a.txt") == bytes)
        }

        /// Discard and Quit goes on to the lane question about a write still running, on the same
        /// held reply, dropping nothing; its Don't Quit then calls the quit off, and every draft in
        /// both windows is still there (fix round 1, I2).
        @Test(.timeLimit(.minutes(10))) func quitDiscardsThenContinuesToTheLaneQuestion() async throws {
            let first = try ResolverStoreTests.stoppedMerge()
            defer { first.remove() }
            let second = try ResolverStoreTests.stoppedMerge()
            defer { second.remove() }
            let pushing = try ScratchRepo("pushing")
            defer { pushing.remove() }
            _ = try HeldTransport.remoteOneCommitBehind(pushing)
            let (a, aCleanup) = await openedTestStore(first)
            defer { aCleanup() }
            let (c, cCleanup) = await openedTestStore(second)
            defer { cCleanup() }
            let backend = TestBackend()
            let (b, bCleanup) = await openedTestStore(pushing, backend: backend)
            defer { bCleanup() }
            defer { await releaseAndSettle([backend], [b]) }
            _ = try #require(await ResolverDraftGuardTests.changedDraft(a))
            _ = try #require(await ResolverDraftGuardTests.changedDraft(c))
            let drafts = [a.resolverDrafts, c.resolverDrafts]
            let gate = backend.hold(.push)
            b.push()
            #expect(await waitUntil("the push parked") { gate.waiting })
            let push = try #require(b.remoteActivity)
            let (questions, restore) = install()
            defer { restore() }

            QuitFlow.delegateWasAsked()
            #expect(QuitGuard.shouldTerminate([a, b, c]) == .terminateLater)
            // Never answer the lane question here by mistake: its Stop and Quit replies later.
            try #require(questions.titles == [ConflictWording.closeQuestion(2)])

            let answer = try #require(questions.answers.first)
            answer(.alertSecondButtonReturn)
            #expect([a.resolverDrafts, c.resolverDrafts] == drafts, "nothing dropped before the quit is certain")
            #expect(questions.titles == [ConflictWording.closeQuestion(2), RemoteWording.quitDuringWriteTitle(push)])
            #expect(questions.replies.isEmpty, "still held, for the lane question")

            let laneAnswer = try #require(questions.answers.dropFirst().first)
            laneAnswer(.alertThirdButtonReturn)
            #expect(questions.replies == [false])
            #expect(!QuitFlow.isUnderWay)
            #expect([a.resolverDrafts, c.resolverDrafts] == drafts, "Don't Quit keeps every draft")
        }

        /// A rejected push calls off deferred Quit after Discard and Quit with its original banner and draft intact.
        @Test(.timeLimit(.minutes(10))) func aWriteEndingUnderTheDraftsQuestionStillCallsTheQuitOff() async throws {
            let conflicted = try ResolverStoreTests.stoppedMerge()
            defer { conflicted.remove() }
            let refusing = try ScratchRepo("refusing")
            defer { refusing.remove() }
            try HiddenWindowTests.refusingRemote(refusing)
            let ref = try refusing.git("ls-remote", "origin", "refs/heads/main")
            try #require(!ref.isEmpty)
            let bytes = try ResolverStoreTests.file(conflicted, "a.txt")
            let test = TestRegistry(hiddenWindows: HiddenWindowRecorder().environment)
            defer { test.remove() }
            let a = await test.opened(conflicted)
            let (b, backend, window) = await HiddenWindowTests.attachedStore(refusing, in: test)
            _ = try #require(await ResolverDraftGuardTests.changedDraft(a))
            let drafts = a.resolverDrafts
            let (events, restoreEvents) = RecordingReplies.install()
            defer { restoreEvents() }
            let (questions, restore) = install()
            defer { restore() }
            defer { await releaseAndSettle([backend], [a, b]) }
            let gate = backend.hold(.push)
            b.push()
            try #require(await waitUntil("the push parked") { gate.waiting })
            let environment = QuitFlow.Environment(
                stores: { test.registry.stores }, sheetsAttached: { false },
                terminate: {}, beep: {}, registry: test.registry)
            questions.onReply = { events.events.append("reply(\($0))") }

            QuitFlow.holdCurrentQuitEvent()
            #expect(QuitFlow.applicationShouldTerminate(environment: environment) == .terminateLater)
            try #require(questions.titles == [ConflictWording.closeQuestion(1)])

            gate.release()
            await waitUntilSettled(b)
            let detail = "\"origin\" refused the push (pre-receive hook declined). Nothing was pushed.\nremote: refused by the test"
            try #require(b.lastLaneMessageToRead == detail)
            #expect(try refusing.git("ls-remote", "origin", "refs/heads/main") == ref)

            let answer = try #require(questions.answers.first)
            answer(.alertSecondButtonReturn)
            #expect(questions.replies == [false])
            #expect(events.events == ["answer(1, -128)", "reply(false)"])
            #expect(!QuitFlow.isUnderWay)
            #expect(questions.titles == [ConflictWording.closeQuestion(1)])
            #expect(b.stickyError == detail && test.registry.window(of: b) === window)
            #expect(a.resolverDrafts == drafts)
            #expect(try ResolverStoreTests.file(conflicted, "a.txt") == bytes)
        }

        /// With every lane free, Discard and Quit quits: a reply of true, on the held path. The
        /// drafts go with the process; nothing dropped them first.
        @Test(.timeLimit(.minutes(10))) func quitDiscardsThenQuitsWhenTheLanesAreFree() async throws {
            let repo = try ResolverStoreTests.stoppedMerge()
            defer { repo.remove() }
            let (store, cleanup) = await openedTestStore(repo)
            defer { cleanup() }
            let draft = try #require(await ResolverDraftGuardTests.changedDraft(store))
            let (questions, restore) = install()
            defer { restore() }

            QuitFlow.delegateWasAsked()
            #expect(QuitGuard.shouldTerminate([store]) == .terminateLater)
            try #require(questions.titles == [ConflictWording.closeQuestion(1)])
            let answer = try #require(questions.answers.first)
            answer(.alertSecondButtonReturn)
            #expect(questions.replies == [true])
            #expect(AppModel.windows.isTerminating)
            #expect(store.resolverDrafts["a.txt"] == draft)
        }

        /// No draft with changes, no question: the lanes decide as before.
        @Test func withNoChangedDraftTheQuitAsksNothing() {
            let (questions, restore) = install()
            defer { restore() }
            QuitFlow.delegateWasAsked()
            #expect(QuitGuard.shouldTerminate([]) == .terminateNow)
            #expect(questions.titles.isEmpty)
        }

        @Test(.timeLimit(.minutes(10))) func stopAndQuitStillStopsVerificationAfterAWriteResult() async throws {
            let repo = try ScratchRepo("stopping")
            defer { repo.remove() }
            try HeldTransport.remoteOneCommitBehind(repo)
            let test = TestRegistry(hiddenWindows: HiddenWindowRecorder().environment)
            defer { test.remove() }
            let (store, backend, window) = await HiddenWindowTests.attachedStore(repo, in: test)
            let (events, restoreEvents) = RecordingReplies.install()
            defer { restoreEvents() }
            let (questions, restore) = install()
            defer { restore() }
            defer { await releaseAndSettle([backend], [store]) }

            let push = backend.hold(.push)
            let fetch = backend.hold(.fetch)
            let fetched = Recorded(false)
            backend.hook(.fetch, .after) { fetched.set(true) }
            store.push()
            try #require(await waitUntil("the original push") { push.waiting })
            let environment = QuitFlow.Environment(
                stores: { test.registry.stores }, sheetsAttached: { false },
                terminate: {}, beep: {}, registry: test.registry)
            questions.onReply = { events.events.append("reply(\($0))") }
            QuitFlow.holdCurrentQuitEvent()
            #expect(QuitFlow.applicationShouldTerminate(environment: environment) == .terminateLater)
            try #require(questions.buttons == [["Wait", "Stop and Quit", "Don't Quit"]])

            store.cancelRemoteActivity()
            push.release()
            try #require(await waitUntil("verification after the canceled write") { fetch.waiting })
            let stopAndQuit = try #require(questions.answers.first)
            stopAndQuit(.alertSecondButtonReturn)
            fetch.release()
            try #require(await waitUntil("the deferred Stop and Quit reply") { !questions.replies.isEmpty })
            #expect(questions.replies == [true])
            #expect(events.events == ["answer(1, 0)", "reply(true)"])
            #expect(questions.answers.count == 1)
            #expect(!fetched.value)
            #expect(test.registry.window(of: store) === window)
        }
    }
}

extension ResolverDraftGuardTests {
    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func anEarlierHiddenCloseAnswerCannotCloseTheWindowAfterItIsHiddenAgain(hasResultAlert: Bool) async throws {
        let repo = try Fixture.stoppedMerge()
        defer { repo.remove() }
        let bare = try repo.makeBareRemote()
        try repo.git("remote", "add", "origin", bare.path)
        try repo.git("tag", "review")
        if hasResultAlert {
            let hook = bare.appending(path: "hooks/pre-receive")
            try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        }
        let recorder = HiddenWindowRecorder()
        let test = TestRegistry(hiddenWindows: recorder.environment)
        defer { test.remove() }
        let (store, backend, window) = await HiddenWindowTests.attachedStore(repo, in: test)
        defer { await releaseAndSettle([backend], [store]) }
        let draft = try #require(await Self.changedDraft(store))

        func hideUntilTagPushFinishes() async throws {
            let count = recorder.alerts.count + recorder.closeQuestions.count
            let tag = backend.hold(.pushTag)
            store.pushTag("review", to: "origin")
            try #require(await waitUntil("the tag push") { tag.waiting })
            #expect(window.delegate?.windowShouldClose?(window) == false)
            tag.release()
            try #require(await waitUntil("the hidden close response") {
                recorder.alerts.count + recorder.closeQuestions.count > count
            })
        }

        try await hideUntilTagPushFinishes()
        let oldAlert = recorder.answer
        let oldDraftQuestion = recorder.closeAnswer
        #expect(test.registry.open(repo.url, kind: .recentOrFinder, front: nil) == .front(store))
        try await hideUntilTagPushFinishes()
        if hasResultAlert {
            let oldClose = try #require(oldAlert)
            oldClose(.close)
            #expect(recorder.closeQuestions.isEmpty, "the earlier alert cannot start a second hide's draft question")
            let current = try #require(recorder.answer)
            current(.show)
        } else {
            let oldDiscard = try #require(oldDraftQuestion)
            oldDiscard(true)
            #expect(recorder.closed.isEmpty && store.isHidden, "the earlier discard cannot close the second hide")
            let current = try #require(recorder.closeAnswer)
            current(false)
        }
        #expect(recorder.fronted == [window, window])
        #expect(!store.isHidden && !store.isClosed && store.resolverDrafts["a.txt"] == draft)
    }
}
