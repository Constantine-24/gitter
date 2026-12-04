import Foundation
import GitCore
import GitCoreTestSupport
import SwiftUI
import Testing

@testable import Gitter

/// The commit table's rows (H1 Task 2, `HistoryRows`): built once per snapshot in `setSnapshot`,
/// with the end row after the last commit — none with no commits — and a graph width that never
/// shrinks while the repository stays open. The end row is never a selection.
@MainActor @Suite(.leavesTheRealDefaultsAlone) struct HistoryRowsTests {
    static let a = "1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d"
    static let b = "2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e"

    static func commit(_ sha: String, parents: [String] = []) -> Commit {
        Commit(
            sha: sha, parents: parents, authorName: "Tester", authorEmail: "t@t",
            authorDate: Date(timeIntervalSince1970: 0), summary: "c", refs: [])
    }

    static func snapshot(
        commits: [Commit], graph: [GraphRow] = [], files: [FileStatus] = [], complete: Bool = true,
        depth: Int = HistoryDepth.page
    ) -> RepoSnapshot {
        RepoSnapshot(
            root: URL(fileURLWithPath: "/nonexistent"),
            status: WorkingCopyStatus(
                headSha: commits.first?.sha, branch: "main", upstream: nil, ahead: 0, behind: 0, files: files),
            refs: RefCollection(localBranches: [], remoteBranches: [], tags: []),
            commits: commits, graph: graph, historyDepth: depth, historyIsComplete: complete)
    }

    // MARK: - Pure

    /// RF1: an empty repository has no end row (the empty state, as today); a history that ends
    /// says so after its last commit, and one that may go on says it is loading.
    @Test func emptySnapshotHasNoEndRow() {
        #expect(HistoryRows.build(nil, previousWidth: nil).rows.isEmpty)
        #expect(HistoryRows.build(Self.snapshot(commits: []), previousWidth: nil).rows.isEmpty)

        let complete = HistoryRows.build(Self.snapshot(commits: [Self.commit(Self.a)]), previousWidth: nil)
        #expect(complete.rows.count == 2)
        #expect(complete.rows.last == .end(.complete))
        #expect(complete.shas == [.commit(Self.a)])

        let more = HistoryRows.build(
            Self.snapshot(commits: [Self.commit(Self.a)], complete: false), previousWidth: nil)
        #expect(more.rows.last == .end(.loading))
        #expect(more.rows.last?.id == .historyEnd)
    }

    /// Ruling 5: at the cap with older commits left, the end row says the list stops there — not
    /// "Loading…" forever, since the store loads no further — and triggers nothing. A history that
    /// ends exactly at the cap is complete, and one short of the cap still loads.
    @Test func theEndRowHasThreeStates() {
        let one = [Self.commit(Self.a)]
        func end(complete: Bool, depth: Int) -> CommitRow? {
            HistoryRows.build(Self.snapshot(commits: one, complete: complete, depth: depth), previousWidth: nil)
                .rows.last
        }
        #expect(end(complete: false, depth: HistoryDepth.page) == .end(.loading))
        #expect(end(complete: false, depth: HistoryDepth.cap - HistoryDepth.page) == .end(.loading))
        #expect(end(complete: true, depth: HistoryDepth.page) == .end(.complete))
        #expect(end(complete: true, depth: HistoryDepth.cap) == .end(.complete))
        #expect(end(complete: false, depth: HistoryDepth.cap) == .end(.capped))

        #expect(CommitRow.End.loading.loadsMore)
        #expect(!CommitRow.End.complete.loadsMore)
        #expect(!CommitRow.End.capped.loadsMore)
        #expect(CommitRow.End.loading.text == HistoryWording.loadingOlder)
        #expect(CommitRow.End.complete.text == HistoryWording.startOfHistory)
        #expect(CommitRow.End.capped.text == HistoryWording.capReached)
    }

    /// Ruling 6: the table scrolls for a reveal once its row is loaded, and only then — handled
    /// before the row is in, the store would drop the deep load.
    @Test func aRevealScrollsOnlyOnceItsRowIsLoaded() {
        let rows = HistoryRows.build(Self.snapshot(commits: [Self.commit(Self.a)]), previousWidth: nil)
        #expect(rows.revealTarget(Self.a) == .commit(Self.a))
        #expect(rows.revealTarget(Self.b) == nil)
        #expect(rows.revealTarget(nil) == nil)
        #expect(HistoryRows.empty.revealTarget(Self.a) == nil)
    }

    /// Ruling 6: the selection's own scroll skips the commit a reveal is for — the reveal's path
    /// scrolls to it — so a reveal never scrolls twice; any other selection still scrolls.
    @Test func theSelectionScrollLeavesAPendingRevealToItsOwnPath() {
        #expect(!HistoryRows.selectionScrolls(to: .commit(Self.a), pendingReveal: Self.a))
        #expect(HistoryRows.selectionScrolls(to: .commit(Self.a), pendingReveal: nil))
        #expect(HistoryRows.selectionScrolls(to: .commit(Self.a), pendingReveal: Self.b))
        #expect(HistoryRows.selectionScrolls(to: .workingCopy, pendingReveal: Self.a))
    }

    /// The working-copy row, the commits with their graph rows, the end row; `shas` is every
    /// selectable row's id in order, which the end row's is not.
    @Test func rowsAreTheWorkingCopyTheCommitsAndTheEnd() {
        let graph = [
            GraphRow(sha: Self.a, lane: 0, edges: [GraphEdge(fromLane: 0, toLane: 0, fromAbove: false)], laneCount: 1),
            GraphRow(sha: Self.b, lane: 0, edges: [], laneCount: 1),
        ]
        let file = FileStatus(path: "f.txt", originalPath: nil, staged: nil, unstaged: .modified)
        let rows = HistoryRows.build(
            Self.snapshot(commits: [Self.commit(Self.a, parents: [Self.b]), Self.commit(Self.b)], graph: graph, files: [file]),
            previousWidth: nil)
        #expect(rows.rows.count == 4)
        #expect(rows.rows.first == .workingCopy(changeCount: 1))
        #expect(rows.shas == [.workingCopy, .commit(Self.a), .commit(Self.b)])
        guard case .commit(let second, let row, let incoming) = rows.rows[2] else {
            Issue.record("row 2 is \(rows.rows[2])")
            return
        }
        #expect(second.sha == Self.b)
        #expect(row == graph[1])
        #expect(incoming)
        #expect(rows.graphWidth == CommitGraphCell.contentWidth(for: graph))
    }

    @Test func widthNeverShrinksAtTheSameDepth() {
        let wide = [GraphRow(sha: Self.a, lane: 0, edges: [], laneCount: 4)]
        let narrow = [GraphRow(sha: Self.a, lane: 0, edges: [], laneCount: 1)]
        let commits = [Self.commit(Self.a)]
        let first = HistoryRows.build(Self.snapshot(commits: commits, graph: wide), previousWidth: nil)
        let fresh = HistoryRows.build(Self.snapshot(commits: commits, graph: narrow), previousWidth: nil)
        #expect(fresh.graphWidth < first.graphWidth)
        let kept = HistoryRows.build(Self.snapshot(commits: commits, graph: narrow), previousWidth: first.graphWidth)
        #expect(kept.graphWidth == first.graphWidth)
        let wider = HistoryRows.build(Self.snapshot(commits: commits, graph: wide), previousWidth: fresh.graphWidth)
        #expect(wider.graphWidth == first.graphWidth)
    }

    /// The next page can introduce many lanes below the visible rows. AppKit can update
    /// NSTableColumn.width while keeping the old cell frames until the window is resized.
    @Test(.timeLimit(.minutes(1))) func olderLanesMoveTheSummaryInTheMountedTable() async throws {
        let first = (0..<500).map { Self.commit("c\($0)", parents: ["c\($0 + 1)"]) }
        let branches = (0..<10).map { "branch\($0)" }
        let older = [Self.commit("c500", parents: branches)] + branches.map { Self.commit($0) }
        let (store, _, cleanup) = makeTestStore()
        defer { cleanup() }
        func load(_ commits: [Commit]) {
            store.setSnapshot(Self.snapshot(commits: commits, graph: GraphLayout.layout(commits)))
        }
        load(first)
        let host = NSHostingView(rootView: CommitListView().environment(store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }

        func historyTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap { historyTable(in: $0) }.first
        }
        try #require(await waitUntil("the history table to lay out its first page") {
            host.layoutSubtreeIfNeeded()
            return historyTable(in: host)?.numberOfRows == first.count + 1
        })
        let table = try #require(historyTable(in: host))
        let firstEnd = table.rect(ofColumn: 1).minX
        table.selectRowIndexes(IndexSet(integer: 398), byExtendingSelection: false)
        #expect(table.selectedRow == 398)
        table.scrollRowToVisible(400)
        let offset = table.visibleRect.minY
        #expect(offset > 0)

        load(first + older)
        try #require(await waitUntil("the history table to lay out its older rows") {
            host.layoutSubtreeIfNeeded()
            return table.numberOfRows == first.count + older.count + 1
        })
        let cell = table.frameOfCell(atColumn: 0, row: first.count)
        #expect(historyTable(in: host) === table)
        #expect(table.selectedRow == 398)
        #expect(table.visibleRect.minY == offset)
        #expect(cell.width >= store.historyRows.graphWidth)
        #expect(table.rect(ofColumn: 1).minX > firstEnd)
        #expect(cell.maxX <= table.rect(ofColumn: 1).minX)
    }

    /// The loaded commits and their merges, as sets built with the rows.
    @Test func loadedAndMergeSetsAreTheSnapshots() {
        let merge = Self.commit(Self.a, parents: [Self.b, "3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f"])
        let rows = HistoryRows.build(Self.snapshot(commits: [merge, Self.commit(Self.b)]), previousWidth: nil)
        #expect(rows.loaded == [Self.a, Self.b])
        #expect(rows.merges == [Self.a])
        #expect(rows.isLoaded(Self.b))
        #expect(!rows.isLoaded("3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f"))
        #expect(HistoryRows.empty.loaded.isEmpty)
    }

    /// The merge test over every loaded row selected (⌘A): a loaded merge among them is found from
    /// the loaded merges; without it, nothing is refused.
    @Test(.timeLimit(.minutes(10))) func aLoadedMergeAmongManySelectedIsFound() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        var stream = ""
        for n in 1...300 {
            if n == 101 {
                stream += DeepHistory.commit("s", mark: 5_002, time: DeepHistory.time(100) + 30, message: "s1", from: 100)
            }
            stream += DeepHistory.commit(
                "main", mark: n, time: DeepHistory.time(n), message: "m\(n)", from: n == 1 ? nil : n - 1,
                merge: n == 110 ? 5_002 : nil)
        }
        try repo.fastImport(stream)
        try repo.git("update-ref", "-d", "refs/heads/s")
        let merge = try repo.git("rev-parse", "refs/heads/main~190").trimmingCharacters(in: .whitespacesAndNewlines)
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let all = try #require(store.snapshot?.commits.map(\.sha))
        #expect(all.count == 301)
        #expect(store.historyRows.merges == [merge])

        #expect(store.historyBlockedReason(for: all) == HistoryWording.mergesInSelection)
        #expect(store.historyBlockedReason(for: all.filter { $0 != merge }) == nil)
    }

    @Test func endRowIsNeverResolvedAsASelection() {
        #expect(CommitSelection.resolve([.historyEnd], previous: [.workingCopy], shown: [.workingCopy]) == nil)
        let both = CommitSelection.resolve(
            [.historyEnd, .commit(Self.a)], previous: [.workingCopy], shown: [.workingCopy, .commit(Self.a)])
        #expect(both == CommitSelection.Resolved(detail: .commit(Self.a), commits: [Self.a]))
        #expect(CommitSelection.table(selection: .historyEnd, commits: []).isEmpty)
    }

    // MARK: - In the store

    /// One build per snapshot set — not per selection, notice or read of the rows.
    @Test(.timeLimit(.minutes(10))) func rowsBuiltOncePerSnapshot() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "one\n", "first")
        try repo.commit("a.txt", "two\n", "second")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let builds = store.historyRowsBuilds
        let loads = store.snapshotLoadCount
        #expect(builds >= 1)
        let rows = store.historyRows

        let sha = try #require(store.snapshot?.commits.first?.sha)
        store.select(.commit(sha))
        store.select(.workingCopy)
        store.showNotice("hello")
        await waitUntilIdle(store)
        _ = store.historyRows
        #expect(store.historyRowsBuilds == builds + (store.snapshotLoadCount - loads))
        #expect(store.historyRows == rows)

        await store.refresh()
        await waitUntilIdle(store)
        #expect(store.historyRowsBuilds == builds + (store.snapshotLoadCount - loads))
        #expect(store.historyRowsBuilds > builds)
    }

    /// RF1 in the store: an empty repository shows no rows at all.
    @Test(.timeLimit(.minutes(10))) func anEmptyRepositoryHasNoRows() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        #expect(store.snapshot?.commits.isEmpty == true)
        #expect(store.historyRows.rows.isEmpty)
    }

    /// The column keeps its width when a refresh needs fewer lanes, and `open()` resets it.
    @Test(.timeLimit(.minutes(10))) func widthNeverShrinksInTheStoreUntilOpen() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "one\n", "first")
        for name in ["b1", "b2", "b3"] {
            try repo.git("switch", "-q", "-c", name, "main")
            try repo.commit("\(name).txt", "x\n", name)
        }
        try repo.git("switch", "-q", "main")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let wide = store.historyRows.graphWidth

        for name in ["b1", "b2", "b3"] { try repo.git("branch", "-q", "-D", name) }
        await store.refresh()
        await waitUntilIdle(store)
        #expect(store.snapshot?.commits.count == 1)
        #expect(CommitGraphCell.contentWidth(for: store.snapshot?.graph ?? []) < wide)
        #expect(store.historyRows.graphWidth == wide)

        await open(store, repo.url)
        #expect(store.historyRows.graphWidth < wide)
    }

    /// The table handing the end row in changes nothing.
    @Test(.timeLimit(.minutes(10))) func endRowIsNotSelectable() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "one\n", "first")
        try repo.commit("a.txt", "two\n", "second")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let sha = try #require(store.snapshot?.commits.first?.sha)
        let shown = store.historyRows.rows.map(\.id)
        #expect(shown.last == .historyEnd)
        store.selectRows([.commit(sha)], shown: shown)
        #expect(store.selection == .commit(sha))

        store.selectRows([.historyEnd], shown: shown)
        #expect(store.selection == .commit(sha))
        #expect(store.selectedCommits == [sha])
        store.select(.historyEnd)
        #expect(store.selection == .commit(sha))
    }
}
