import Foundation
import GitCore
import GitterSyntax
import Testing

@testable import Gitter

@MainActor @Suite(.leavesTheRealDefaultsAlone) struct WorkingCopyReviewStoreTests {
    @Test(.timeLimit(.minutes(10))) func twoLayersAndReviewSelectionLeaveTheComposerAndBrowserAlone() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("z.txt", "original\n", "base")
        try repo.write("z.txt", "staged\n")
        try repo.git("add", "--", "z.txt")
        try repo.write("z.txt", "original\n")
        try repo.write("folder/next.swift", "let next = 42\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        store.select("z.txt", staged: true)
        await store.diffTask?.value
        store.draft.subject = "Unfinished draft"
        let browserDiff = store.diff

        store.beginWorkingCopyReview()
        let review = try #require(store.workingCopyReview)
        await waitUntilIdle(store)
        #expect(review.selectedID == Data("z.txt".utf8))
        guard case .loaded(let staged) = review.staged, case .loaded(let unstaged) = review.unstaged else {
            Issue.record("Both sides must load for a file changed back on disk")
            return
        }
        #expect(staged.first?.hunks.first?.lines.last?.text == "staged")
        #expect(unstaged.first?.hunks.first?.lines.last?.text == "original")
        store.selectWorkingCopyReviewFile(Data("folder/next.swift".utf8))
        await waitUntilIdle(store)
        #expect(review.selectedID == Data("folder/next.swift".utf8))
        #expect(review.staged == .absent)
        #expect(!review.unstagedSyntax.isEmpty)
        #expect(store.selectedPath == "z.txt")
        #expect(store.diff == browserDiff)
        store.endWorkingCopyReview()
        #expect(store.workingCopyReview == nil)
        #expect(store.selectedPath == "z.txt")
        #expect(store.stagedView)
        #expect(store.draft.subject == "Unfinished draft")
    }

    @Test(.timeLimit(.minutes(10))) func refreshRetainsASelectionUntilItsFileLeaves() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.write("a", "first\n")
        try repo.write("b", "second\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        store.beginWorkingCopyReview()
        let review = try #require(store.workingCopyReview)
        await waitUntilIdle(store)
        #expect(review.selectedID == Data("a".utf8))
        store.selectWorkingCopyReviewFile(Data("b".utf8))
        try repo.write("b", "changed\n")
        await store.refresh()
        await waitUntilIdle(store)
        #expect(review.selectedID == Data("b".utf8))
        guard case .loaded(let patches) = review.unstaged else {
            Issue.record("Expected the refreshed worktree diff")
            return
        }
        #expect(patches.first?.hunks.first?.lines.last?.text == "changed")
        try FileManager.default.removeItem(at: repo.url.appending(path: "b"))
        await store.refresh()
        await waitUntilIdle(store)
        #expect(review.tree.firstFile?.path == "a")
        #expect(review.selectedID == nil)
        #expect(review.unstaged == .absent)
    }

    @Test(.timeLimit(.minutes(10))) func aClickDuringRefreshSelectsTheFileInTheNewList() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.write("a", "first\n")
        try repo.write("b", "second\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }
        store.beginWorkingCopyReview()
        let review = try #require(store.workingCopyReview)
        await waitUntilIdle(store)
        #expect(review.selectedID == Data("a".utf8))

        let list = backend.hold(.workingCopyReviewFiles)
        await store.refresh()
        await waitUntil("review's refresh is parked") { list.waiting }
        #expect(review.isLoadingFiles)
        store.selectWorkingCopyReviewFile(Data("b".utf8))
        list.release()
        await waitUntilIdle(store)
        #expect(!review.isLoadingFiles)
        #expect(review.selectedID == Data("b".utf8))
        guard case .loaded(let patches) = review.unstaged else {
            Issue.record("The second file should have its own diff after refresh")
            return
        }
        #expect(patches.first?.displayPath == "b")
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func aPreparedTagDeletionReturnsToTheBrowserBeforeItsSheet(enterReview: Bool) async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("tracked", "base\n", "base")
        try repo.git("tag", "keep")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }
        store.draft.subject = "Keep this draft"
        let tag = try #require(store.tag(named: "keep"))
        let plan = backend.hold(.remotesFetchingNoTags)
        store.requestDeleteTag(tag)
        await waitUntil("Delete Tag is reading the local configuration") { plan.waiting }
        #expect(store.activeSheet == nil)
        if enterReview {
            store.beginWorkingCopyReview()
            #expect(store.workingCopyReview != nil)
        }
        plan.release()
        await waitUntil("the prepared tag question") { store.activeSheet != nil }
        #expect(store.workingCopyReview == nil)
        #expect(store.activeSheet == .deleteTag(tag, comesBackFrom: [], noTagsFrom: []))
        #expect(store.draft.subject == "Keep this draft")
        #expect(!backend.calls.contains(.deleteTag))
        #expect(try repo.git("tag", "--list", "keep") == "keep\n")
    }

    @Test(.timeLimit(.minutes(10))) func replacingAGitlinkLeavesTheRegularUnstagedChangeReadable() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("file", "base\n", "base")
        let commit = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try repo.git("update-index", "--add", "--cacheinfo", "160000", commit, "link")
        try repo.git("commit", "-m", "gitlink")
        try repo.write("link", "index text\n")
        try repo.git("add", "--", "link")
        try repo.write("link", "worktree text\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        store.beginWorkingCopyReview()
        let review = try #require(store.workingCopyReview)
        await waitUntilIdle(store)
        let file = try #require(review.tree.file(id: Data("link".utf8)))
        let staged = try #require(file.staged)
        let unstaged = try #require(file.unstaged)
        #expect(WorkingCopyReviewWording.special(staged, staged: true) == "Submodule")
        #expect(WorkingCopyReviewWording.special(unstaged, staged: false) == nil)
        #expect(review.staged == .absent)
        guard case .loaded(let patches) = review.unstaged else {
            Issue.record("The regular file's unstaged diff should load")
            return
        }
        #expect(patches.first?.hunks.first?.lines.last?.text == "worktree text")
    }

    @Test(.timeLimit(.minutes(10))) func failedReadsStayInReviewAndRetryReadsBothLayers() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("x", "initial\n", "base")
        try repo.write("x", "index\n")
        try repo.git("add", "--", "x")
        try repo.write("x", "disk\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        backend.fail(.workingCopyReviewFiles, with: CocoaError(.fileReadNoPermission))
        store.beginWorkingCopyReview()
        let review = try #require(store.workingCopyReview)
        await waitUntilIdle(store)
        #expect(review.filesError != nil)
        #expect(store.lastError == nil)
        backend.fail(.workingCopyReviewDiff, with: WorkingCopyReviewError.patchTooLarge)
        store.retryWorkingCopyReview()
        await waitUntilIdle(store)
        #expect(review.filesError == nil)
        switch (review.staged, review.unstaged) {
        case (.failed(let message), .loaded), (.loaded, .failed(let message)):
            #expect(message == "This change is too large to preview.")
        default: Issue.record("A failure in one layer must leave the other readable")
        }
        #expect(store.lastError == nil)
        store.retryWorkingCopyReview()
        await waitUntilIdle(store)
        guard case .loaded = review.staged, case .loaded = review.unstaged else {
            Issue.record("Retry must reload the failed layer")
            return
        }
    }

    @Test(.timeLimit(.minutes(10))) func oldDiffCannotReplaceANewerFileOrReopenAClosedReview() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.write("a", "first\n")
        try repo.write("b", "second\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }
        let oldDiff = backend.hold(.workingCopyReviewDiff)
        store.beginWorkingCopyReview()
        let review = try #require(store.workingCopyReview)
        await waitUntil("first file's parked diff") { oldDiff.waiting }
        let heldTask = review.unstagedTask
        store.selectWorkingCopyReviewFile(Data("b".utf8))
        await waitUntilIdle(store)
        oldDiff.release()
        await heldTask?.value
        guard case .loaded(let patches) = review.unstaged else {
            Issue.record("Second file's diff disappeared")
            return
        }
        #expect(patches.first?.displayPath == "b")

        let oldList = backend.hold(.workingCopyReviewFiles)
        store.retryWorkingCopyReview()
        await waitUntil("parked list") { oldList.waiting }
        let listTask = review.filesTask
        store.endWorkingCopyReview()
        store.beginWorkingCopyReview()
        let next = try #require(store.workingCopyReview)
        await waitUntilIdle(store)
        #expect(next !== review)
        #expect(next.selectedID == Data("a".utf8))
        oldList.release()
        await listTask?.value
        #expect(store.workingCopyReview === next)
        #expect(next.selectedID == Data("a".utf8))
        store.close()
        #expect(store.workingCopyReview == nil)
        store.beginWorkingCopyReview()
        #expect(store.workingCopyReview == nil)
    }

    @Test(.timeLimit(.minutes(10))) func replacingTheRepositoryOrClosingItDropsAParkedRead() async throws {
        let first = try ScratchRepo("first")
        defer { first.remove() }
        let second = try ScratchRepo("second")
        defer { second.remove() }
        try first.write("old", "first\n")
        try second.write("new", "second\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(first, backend: backend)
        defer { cleanup() }
        defer { await releaseAndSettle([backend], [store]) }
        let list = backend.hold(.workingCopyReviewFiles)
        store.beginWorkingCopyReview()
        await waitUntil("old repository's list") { list.waiting }
        let oldListTask = store.workingCopyReview?.filesTask
        await open(store, second.url)
        #expect(store.workingCopyReview == nil)
        let diff = backend.hold(.workingCopyReviewDiff)
        store.beginWorkingCopyReview()
        await waitUntil("new repository's diff") { diff.waiting }
        let current = try #require(store.workingCopyReview)
        let oldDiffTask = current.unstagedTask
        list.release()
        await oldListTask?.value
        #expect(store.workingCopyReview === current)
        #expect(current.selectedID == Data("new".utf8))
        store.close()
        diff.release()
        await oldDiffTask?.value
        #expect(store.workingCopyReview == nil)
        #expect(current.unstaged == .absent)
    }

    @Test(.timeLimit(.minutes(10))) func reviewMenuAvailabilityFollowsTheVisibleWindow() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("file", "one\n", "one")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let sha = try #require(store.snapshot?.commits.first?.sha)
        store.select(.commit(sha))
        #expect(!store.canBeginWorkingCopyReview)
        store.select(.workingCopy)
        store.activeSheet = .stash(selectedPaths: [])
        #expect(!store.canBeginWorkingCopyReview)
        store.beginWorkingCopyReview()
        #expect(store.workingCopyReview == nil)
        store.activeSheet = nil
        store.setHidden(true)
        #expect(!store.canBeginWorkingCopyReview)
        store.setHidden(false)
        #expect(store.canBeginWorkingCopyReview)
        #expect(!RepositoryCommands.isOff(store) { _ in nil })
        store.beginWorkingCopyReview()
        #expect(!store.canBeginWorkingCopyReview)
        #expect(RepositoryCommands.isOff(store) { _ in nil })
        #expect(!RepositoryCommands.refreshIsOff(store))
        #expect(!store.canCopyAllChanges)
        await waitUntilIdle(store)
        #expect(store.workingCopyReview?.tree.roots.isEmpty == true)
        store.endWorkingCopyReview()
        #expect(store.canBeginWorkingCopyReview)
    }

    @Test(.timeLimit(.minutes(10))) func partialHunksColourTheirOwnRowsWithoutFetchingSourceBlobs() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let lead = (1...10).map { "let line\($0) = \($0)\n" }.joined()
        try repo.commit("lines.swift", lead + "let end = 1\n", "base")
        try repo.write("lines.swift", lead + "let end = 2\n")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        store.beginWorkingCopyReview()
        let review = try #require(store.workingCopyReview)
        await waitUntilIdle(store)
        guard case .loaded(let files) = review.unstaged else {
            Issue.record("Expected an unstaged Swift patch")
            return
        }
        let file = try #require(files.first)
        let hunk = try #require(file.hunks.first)
        #expect(hunk.oldStart > 1)
        let removed = try #require(hunk.lines.first { $0.kind == .removed })
        let added = try #require(hunk.lines.first { $0.kind == .added })
        #expect(review.unstagedSyntax[file.id]?[removed.id]?.isEmpty == false)
        #expect(review.unstagedSyntax[file.id]?[added.id]?.isEmpty == false)
        #expect(!backend.calls.contains(.blobBytes))
    }

    @Test(.timeLimit(.minutes(10))) func bannersKeepMessagesWhileReviewHidesTheirActions() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let hosted = HarnessControlsTests.Hosted(MainWindow())
        defer { await hosted.close() }
        let store = hosted.store
        await open(store, repo.url)
        store.showStickyError("Rejected push")
        store.setRejectedPush(RejectedPush(branch: "main", remote: "origin", remoteRef: "refs/heads/main",
                                           rejection: .fetchFirst, banner: "Rejected push"))
        store.setNotice(Notice(text: "Finished discard", actions: [.undoDiscard([])]))
        store.setStickyNotice(Notice(text: "New worktree", actions: [.openWorktree("/test-worktree")]))
        let labels = Set(["Force Push…", DiscardWording.undoButton, WorktreeWording.openNoticeButton])
        func visible() -> Set<String> { labels.intersection(hosted.controls.map(\.label)) }

        await waitUntil("all three browser banners offer actions") { visible() == labels }
        store.beginWorkingCopyReview()
        await waitUntil("review removes actions from all three banners") { visible().isEmpty }
        #expect(store.lastError == "Rejected push")
        #expect(store.notice?.text == "Finished discard")
        #expect(store.stickyNotice?.text == "New worktree")
        store.endWorkingCopyReview()
        await waitUntil("Done restores all three banner actions") { visible() == labels }
        store.beginWorkingCopyReview()
        store.dismissError()
        store.dismissNotice()
        store.dismissStickyNotice()
        #expect(store.lastError == nil && store.notice == nil && store.stickyNotice == nil)
        store.close()
    }

    @Test func reviewLimitsTheTotalInputAndNumberOfParsesForAFile() async throws {
        func addedDiff(hunks: Int, padding: Int) -> FileDiff {
            let comment = "//" + String(repeating: "x", count: padding)
            let sections = (0..<hunks).map { index in
                let start = index * 10 + 1
                let rows = [DiffLine(id: index * 2, kind: .added, oldNumber: nil, newNumber: start, text: comment),
                            DiffLine(id: index * 2 + 1, kind: .added, oldNumber: nil, newNumber: start + 1, text: "let a = 1")]
                return Hunk(header: "@@ \(index) @@", oldStart: start, oldCount: 0, newStart: start, newCount: rows.count, lines: rows)
            }
            return FileDiff(oldPath: "file.swift", newPath: "file.swift", kind: .modified, isBinary: false, hunks: sections)
        }
        let control = addedDiff(hunks: 2, padding: 10)
        let oversized = addedDiff(hunks: 2, padding: SyntaxHighlighter.maxBytes / 2)
        let fragmented = addedDiff(hunks: 33, padding: 0)
        #expect(!(await DiffSyntax.reviewColours(for: [control])).isEmpty)
        #expect((await DiffSyntax.reviewColours(for: [oversized])).isEmpty)
        #expect((await DiffSyntax.reviewColours(for: [fragmented])).isEmpty)
    }

    @Test(arguments: ["#!/bin/sh", "old plain text"])
    func aChangedOrNewShebangColoursTheNewSideAsPython(oldFirst: String) async throws {
        let text = """
        diff --git a/tool b/tool
        --- a/tool
        +++ b/tool
        @@ -1,2 +1,2 @@
        -\(oldFirst)
        -echo hello
        +#!/usr/bin/env python3
        +def answer(): return 42

        """
        let diff = try #require(DiffParser.parse(Data(text.utf8)).first)
        let added = try #require(diff.hunks.first?.lines.last)
        let colours = await DiffSyntax.reviewColours(for: [diff])
        #expect(colours[diff.id]?[added.id]?.contains(SyntaxToken(range: 0..<3, kind: .keyword)) == true)
    }
}
