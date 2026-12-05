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
        #expect(!HistoryRows.selectionScrolls(to: .workingCopy, pendingReveal: Self.a))
        #expect(!HistoryRows.selectionScrolls(to: .workingCopy, pendingReveal: nil))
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

    @Test(.timeLimit(.minutes(1))) func adjacentDaysHaveTheirOwnRowsWithoutChangingCommitOrder() async throws {
        func commit(_ sha: String, _ date: TimeInterval, parents: [String] = []) -> Commit {
            Commit(sha: sha, parents: parents, authorName: "Tester", authorEmail: "t@t",
                   authorDate: Date(timeIntervalSince1970: date), summary: sha, refs: [])
        }
        let commits = [
            commit("newest", 172_800, parents: ["same-day", "older"]),
            commit("same-day", 172_800, parents: ["clock-skew"]),
            commit("older", 0, parents: ["clock-skew"]),
            commit("clock-skew", 172_800),
        ]
        let (store, _, cleanup) = makeTestStore()
        defer { cleanup() }
        store.setSnapshot(Self.snapshot(commits: commits, graph: GraphLayout.layout(commits)))
        let host = NSHostingView(rootView: CommitListView().environment(store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        try #require(await waitUntil("the history table to mount") {
            host.layoutSubtreeIfNeeded()
            return Self.historyTable(in: host)?.numberOfRows ?? 0 >= commits.count
        })
        let table = try #require(Self.historyTable(in: host))
        #expect(table.numberOfRows == 8) // Four commits, three day bands, and the end.
        #expect(store.historyRows.shas == commits.map { .commit($0.sha) })
        let dateRows = store.historyRows.journal.filter {
            if case .day = $0 { return true }
            return false
        }
        #expect(dateRows.map(\.id) == [.day(firstCommit: "newest"), .day(firstCommit: "older"), .day(firstCommit: "clock-skew")])
        #expect(dateRows.allSatisfy { !$0.isSelectable })
        guard case .day(_, _, let lanes) = store.historyRows.journal[3] else {
            Issue.record("The second date band should come immediately after the second commit")
            return
        }
        #expect(lanes == [0, 1])
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        NotificationCenter.default.post(name: NSTableView.selectionDidChangeNotification, object: table)
        try #require(await waitUntil("the selectable commit before the date band to be selected") {
            store.selection == .commit("same-day")
        })
        let downArrow = String(try #require(UnicodeScalar(NSDownArrowFunctionKey)))
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: downArrow, charactersIgnoringModifiers: downArrow, isARepeat: false, keyCode: 125))
        table.keyDown(with: key)
        #expect(table.selectedRow == 4)
    }

    @Test(.timeLimit(.minutes(1))) func switchingToWorkingCopyKeepsTheMountedJournalAndItsScrollOrigin() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let stream = (1...80).map { number in
            DeepHistory.commit("main", mark: number, time: DeepHistory.time(1),
                               message: "commit \(number)", from: number == 1 ? nil : number - 1)
        }.joined()
        try repo.fastImport(stream)
        try repo.write("main.txt", "staged\n")
        try repo.git("add", "--", "main.txt")
        try repo.write("main.txt", "unstaged\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let commits = try #require(store.snapshot?.commits)
        try #require(commits.count == 80)
        let inspected = commits[30].sha
        store.select(.commit(inspected))
        await waitUntilIdle(store)

        let host = NSHostingView(rootView: MainWindow().environment(store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        try #require(await waitUntil("the full-height history table to mount") {
            host.layoutSubtreeIfNeeded()
            return Self.historyTable(in: host)?.numberOfRows ?? 0 >= commits.count
        })
        let table = try #require(Self.historyTable(in: host))
        let split = try #require(SplitViewAutosave.enclosingSplitView(of: table))
        let scroll = try #require(table.enclosingScrollView)
        let clip = scroll.contentView
        #expect(split.isVertical)
        split.setPosition(360, ofDividerAt: 0)
        host.layoutSubtreeIfNeeded()
        let browsingWidth = split.arrangedSubviews[0].frame.width
        var requested = clip.bounds
        requested.origin = NSPoint(x: 38, y: table.rect(ofRow: 30).minY + 5)
        clip.scroll(to: clip.constrainBoundsRect(requested).origin)
        scroll.reflectScrolledClipView(clip)
        let origin = clip.bounds.origin
        let browsingViewportWidth = clip.bounds.width
        try #require(origin.x > 0)
        try #require(origin.y > 0)

        store.select(.workingCopy)
        try #require(await waitUntil("Working Copy to put the same history table above its diff") {
            host.layoutSubtreeIfNeeded()
            return !split.isVertical && clip.bounds.width > browsingViewportWidth + 400
        })
        #expect(Self.historyTable(in: host) === table)
        #expect(abs(clip.bounds.minY - origin.y) < 1)
        #expect(clip.bounds.minX < origin.x)
        #expect(store.stagedFiles.map(\.path) == ["main.txt"])
        #expect(store.unstagedFiles.map(\.path) == ["main.txt"])
        store.select("main.txt", staged: false)
        await waitUntilIdle(store)
        #expect(store.diff.count == 1)
        #expect(!store.diffIsStaged)

        store.openSearch()
        try #require(await waitUntil("Find with an empty query to use the full-height layout") {
            host.layoutSubtreeIfNeeded()
            return split.isVertical && store.commitSearch != nil
        })
        #expect(Self.historyTable(in: host) === table)
        store.leaveSearch()
        try #require(await waitUntil("Find to give the wide workspace back to Working Copy") {
            host.layoutSubtreeIfNeeded()
            return !split.isVertical && store.commitSearch == nil
        })
        #expect(abs(clip.bounds.minY - origin.y) < 1)
        let first = table.row(at: NSPoint(x: 20, y: table.visibleRect.minY + 1))
        let commitRow = 32 // The inspected commit follows the Working Copy row and first day band.
        #expect(first <= commitRow)
        table.selectRowIndexes(IndexSet(integer: commitRow), byExtendingSelection: false)
        NotificationCenter.default.post(name: NSTableView.selectionDidChangeNotification, object: table)

        try #require(await waitUntil("a commit selected in the Journal to restore the side-by-side layout") {
            host.layoutSubtreeIfNeeded()
            return split.isVertical && store.selection == .commit(inspected)
        })
        #expect(Self.historyTable(in: host) === table)
        #expect(abs(clip.bounds.minY - origin.y) < 1)
        #expect(abs(clip.bounds.minX - origin.x) < 1)
        #expect(abs(split.arrangedSubviews[0].frame.width - browsingWidth) < 1)
        #expect(split.autosaveName == nil)
    }

    @Test(.timeLimit(.minutes(1))) func closingFindReturnsTheKeyboardToTheMountedHistoryTable() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "a\n", "first commit")
        try repo.commit("b.txt", "b\n", "second commit")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let commit = try #require(store.snapshot?.commits.first?.sha)
        store.select(.commit(commit))
        await waitUntilIdle(store)

        let host = NSHostingView(rootView: MainWindow().environment(store))
        let window = HistoryFocusTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                                            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        try #require(await waitUntil("the original History table to mount") {
            host.layoutSubtreeIfNeeded()
            return Self.historyTable(in: host)?.numberOfRows ?? 0 >= 4
        })
        let table = try #require(Self.historyTable(in: host))
        let originalRows = table.selectedRowIndexes
        try #require(!originalRows.isEmpty)
        try #require(window.makeFirstResponder(table) && window.firstResponder === table)
        let split = try #require(SplitViewAutosave.enclosingSplitView(of: table))
        // AppKit's sidebar selector lookup asks the split's delegate. Catch accidental
        // self-delegation here before the menu can recursively query the split.
        try #require(split.delegate !== split)
        #expect(!split.responds(to: #selector(NSSplitViewController.toggleSidebar(_:))))

        for query in ["", "first"] {
            store.openSearch()
            try #require(await waitUntil("the Find query to take keyboard focus") {
                host.layoutSubtreeIfNeeded()
                return (window.firstResponder as? NSTextView)?.isFieldEditor == true
            })
            store.setSearchQuery(query)
            await waitUntilIdle(store)
            host.layoutSubtreeIfNeeded()
            #expect(store.showsSearchResults == !query.isEmpty)
            try #require(window.firstResponder !== table)
            store.leaveSearch()
            try #require(await waitUntil("the existing History table to take back keyboard focus") {
                host.layoutSubtreeIfNeeded()
                return window.firstResponder === table
            })
            #expect(Self.historyTable(in: host) === table)
            #expect(table.selectedRowIndexes == originalRows)
            #expect(store.selection == .commit(commit))
        }
    }

    /// Xcode's app test host is inactive. Supply key-window eligibility while letting AppKit
    /// handle the real field editor and table first responders.
    private final class HistoryFocusTestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    @Test(.timeLimit(.minutes(1))) func linePicksSurviveFindAndIdenticalReadsButResetWhenTheDisplayedDiffChanges() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "head-a\n", "first file")
        try repo.commit("b.txt", "head-b\n", "second file")
        try repo.write("a.txt", "index-a\n")
        try repo.git("add", "--", "a.txt")
        try repo.write("a.txt", "work-a\n")
        try repo.write("b.txt", "work-b\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        store.select("a.txt", staged: false)
        await waitUntilIdle(store)

        let host = NSHostingView(rootView: MainWindow().environment(store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 750),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        func element(_ title: String, in node: AnyObject) -> AnyObject? {
            if node.accessibilityLabel?() == title || node.accessibilityTitle?() == title {
                return node
            }
            if node.accessibilityRole?() == .staticText {
                let value: (() -> String?)? = node.accessibilityValue
                if value?() == title { return node }
            }
            return node.accessibilityChildren?()?.lazy.compactMap { element(title, in: $0 as AnyObject) }.first
        }
        func visible(_ title: String) -> Bool {
            host.layoutSubtreeIfNeeded()
            return element(title, in: host) != nil
        }
        func pick(_ text: String) async throws {
            let line = try #require(store.diff.flatMap(\.hunks).flatMap(\.lines).first {
                $0.displayText == text && $0.kind != .context
            })
            let label = "Toggle diff line \(line.id)"
            let key = ObjectIdentifier(store)
            try #require(await waitUntil("the mounted gutter action for \(text)") {
                host.layoutSubtreeIfNeeded()
                return HarnessControls.shared.controls(store: key).contains { $0.label == label && $0.isEnabled }
            })
            try #require(HarnessControls.shared.act(label, value: nil, kind: .button, store: key) == nil)
        }

        try #require(await waitUntil("the original hunk and its removed line to be displayed") {
            visible("Stage Hunk") && visible("index-a")
        })
        try await pick("index-a")
        try #require(await waitUntil("the gutter action to select one line") { visible("Stage 1 Line") })

        let table = try #require(Self.historyTable(in: host))
        let split = try #require(SplitViewAutosave.enclosingSplitView(of: table))
        store.openSearch()
        try #require(await waitUntil("Find to use the taller browsing layout") {
            host.layoutSubtreeIfNeeded()
            return split.isVertical
        })
        #expect(visible("Stage 1 Line"))
        store.leaveSearch()
        try #require(await waitUntil("Working Copy to take the wide layout again") {
            host.layoutSubtreeIfNeeded()
            return !split.isVertical
        })
        #expect(visible("Stage 1 Line"))

        store.loadDiff()
        await waitUntilIdle(store)
        #expect(visible("Stage 1 Line"))
        try repo.write("a.txt", "new-work-a\n")
        store.loadDiff()
        await waitUntilIdle(store)
        try #require(await waitUntil("the changed diff to clear its old pick") {
            visible("Stage Hunk") && visible("new-work-a")
        })
        try await pick("index-a")
        try #require(await waitUntil("a new pick after refresh") { visible("Stage 1 Line") })
        store.select("a.txt", staged: true)
        await waitUntilIdle(store)
        try #require(await waitUntil("the staged side to start with a whole-hunk action") { visible("Unstage Hunk") })
        try await pick("head-a")
        try #require(await waitUntil("a pick in the staged diff") { visible("Unstage 1 Line") })
        store.select("b.txt", staged: false)
        await waitUntilIdle(store)
        try #require(await waitUntil("the new file to start with no lines selected") {
            visible("Stage Hunk") && visible("work-b")
        })
    }

    private static func historyTable(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView, table.numberOfColumns >= 5 { return table }
        return view.subviews.lazy.compactMap { historyTable(in: $0) }.first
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
            return historyTable(in: host)?.numberOfRows == first.count + 2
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
            return table.numberOfRows == first.count + older.count + 2
        })
        let cell = table.frameOfCell(atColumn: 0, row: first.count + 1)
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
