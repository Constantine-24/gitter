import AppKit
import Foundation
import GitCore
import SwiftUI
import Testing

@testable import Gitter

@MainActor @Suite(.leavesTheRealDefaultsAlone)
struct StashVisibilitySidebarTests {
    @Test(.timeLimit(.minutes(10)))
    func hiddenEntriesDoNotUseTheLimitOrCountAsSearchMatches() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("f", "base\n", "base")
        for number in 1...7 {
            try repo.write("f", "edited \(number)\n")
            try repo.git("stash", "push", "-m", "item \(number)")
        }
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let seventh = try #require(store.stashes.first)
        #expect(store.stashList(store.sidebarRows).toggle == "Show All 7 Stashes")
        #expect(store.setStashHidden(true, sha: seventh.sha))

        #expect(store.sidebarHeaderCount(.stashes) == 6)
        #expect(store.stashList(store.sidebarRows).rows.map(\.index) == [1, 2, 3, 4, 5])
        #expect(store.stashList(store.sidebarRows).toggle == "Show All 6 Stashes")
        store.showsAllStashes = true
        #expect(store.stashList(store.sidebarRows).rows.map(\.index) == [1, 2, 3, 4, 5, 6])

        store.sidebarFilter = "item 7"
        #expect(store.sidebarRows.stashesHaveNoMatches)
        #expect(store.sidebarRows.matchCount == 0)
        #expect(store.stashList(store.sidebarRows).rows.isEmpty)
        #expect(store.setStashHidden(false, sha: seventh.sha))
        #expect(store.sidebarRows.matchCount == 1)
        #expect(store.stashList(store.sidebarRows).rows == [seventh])
    }

    @Test(.timeLimit(.minutes(10)))
    func hidingTheLastSHAOnlyMovesTheInitiatingSelection() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "edited\n")
        try repo.git("stash", "push", "-m", "shared edit")
        let sha = try repo.git("rev-parse", "refs/stash").trimmingCharacters(in: .newlines)
        try repo.write("f", "neighbor\n")
        try repo.git("stash", "push", "-m", "neighbor")
        try repo.git("stash", "store", "-m", "same object twice", sha)
        try repo.git("stash", "drop", "stash@{1}")
        let windows = TestRegistry()
        defer { windows.remove() }
        let store = await windows.opened(repo)
        let sibling = await windows.opened(repo)
        try #require(store.stashes.map(\.sha) == [sha, sha])
        store.selectFromSidebar(.stash(sha))
        sibling.selectFromSidebar(.stash(sha))
        try #require(await waitUntil("both details load") { store.stashContents != nil && sibling.stashContents != nil })

        try #require(store.setStashHidden(true, sha: sha))
        #expect(store.selection == .workingCopy)
        #expect(sibling.selection == .stash(sha))
        #expect(sibling.stashContents != nil)
        #expect(store.sidebarRows.showsStashes)
        #expect(store.sidebarRows.hiddenStashes.map(\.index) == [0, 1])
        #expect(store.stashList(store.sidebarRows).rows.isEmpty)
        #expect(sibling.stashList(sibling.sidebarRows).rows.isEmpty)
        #expect(store.sidebarHeaderCount(.stashes) == 0)
        #expect(store.stashes.map(\.sha) == [sha, sha])
        #expect(StashWording.visibilityAction(hidden: false, count: 2) == "Hide from Gitter (2 entries)")
        #expect(StashWording.visibilityAction(hidden: true, count: 2) == "Show Again (2 entries)")
    }

    @Test(.timeLimit(.minutes(10)))
    func theNativeMenuAndAllHiddenDisclosureRestoreAStashAtNarrowWidth() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "edited\n")
        try repo.git("stash", "push", "-m", "hidden entry")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let stash = try #require(store.stashes.first)
        store.selectFromSidebar(.stash(stash.sha))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 300), styleMask: [.titled],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let visibility = store.sidebarRows.stashVisibilityAction(sha: stash.sha)
        let menu = NSHostingView(rootView: VStack { StashMenu(stash: stash, visibility: visibility) }.environment(store))
        window.contentView = menu
        menu.layoutSubtreeIfNeeded()
        try #require(Self.accessibleElement(in: menu, named: "Apply and Keep Stash") != nil)
        let hide = try #require(Self.accessibleElement(in: menu, named: "Hide from Gitter"))
        try #require(hide.accessibilityPerformPress?() == true)
        #expect(store.selection == .workingCopy)

        store.sidebarFilter = "hidden entry"
        let sidebar = NSHostingView(rootView: VStack { StashesSection(rows: store.sidebarRows) }.environment(store))
        window.contentView = sidebar
        sidebar.layoutSubtreeIfNeeded()
        let group = Self.accessibleElement(in: sidebar, named: "Hidden Stashes (1)")
        let collapsedShow = Self.accessibleElement(in: sidebar, named: "Show Again")
        #expect(collapsedShow == nil)
        let disclosure = try #require(group, "The all-hidden disclosure must be visible")
        try #require(disclosure.accessibilityPerformPress?() == true)
        await Task.yield()
        sidebar.layoutSubtreeIfNeeded()
        let expandedShow = Self.accessibleElement(in: sidebar, named: "Show Again")
        let show = try #require(expandedShow)
        try #require(show.accessibilityPerformPress?() == true)
        #expect(store.sidebarRows.stashes == [stash])
    }

    private static func accessibleElement(in root: Any, named name: String) -> AnyObject? {
        // SwiftUI's accessibility nodes implement the Objective-C selectors.
        let node = root as AnyObject
        if node.accessibilityLabel?() == name || node.accessibilityTitle?() == name { return node }
        for child in node.accessibilityChildren?() ?? [] {
            if let match = accessibleElement(in: child, named: name) { return match }
        }
        return nil
    }

    @Test(.timeLimit(.minutes(10)))
    func theOriginalShowCopyNoticeFindsTheReindexedHiddenRecord() async throws {
        let repo = try ResolverStoreTests.stoppedMerge()
        defer { repo.remove() }
        let windows = TestRegistry()
        defer { windows.remove() }
        let linked = repo.directory.appending(path: "linked")
        try repo.git("worktree", "add", "--detach", linked.path, "HEAD")
        try repo.write("a.txt", "edited in an editor\n")
        let store = await windows.opened(repo)
        let draft = try #require(await ResolverStoreTests.openDraft(store))
        store.resolverTakeRest(.ours)
        store.resolveFocusedFile()
        await waitUntilIdle(store)
        let pending = PendingResolution.blocks([.ours, .ours])
        try #require(store.activeSheet == .replaceHandEdited(draft.snapshot, pending))
        store.confirmReplaceHandEdited(draft.snapshot, pending)
        await waitUntilIdle(store)
        let notice = try #require(store.stickyNotice)
        let action = try #require(notice.actions.first)
        guard case .showStash(let original) = action else {
            Issue.record("Expected the original Show Copy action")
            return
        }
        #expect(original.index == 0)

        try Data("newer stash\n".utf8).write(to: linked.appending(path: "a.txt"))
        try repo.git("-C", linked.path, "stash", "push", "-m", "newer neighbor")
        await store.refresh()
        await waitUntilIdle(store)
        let sibling = windows.registry.makeStore()
        await open(sibling, linked)
        let current = try #require(store.stashes.last)
        try #require(current.sha == original.sha && current.index == 1)
        try #require(store.setStashHidden(true, sha: original.sha))
        #expect(store.sidebarRows.stashes.map(\.index) == [0])
        #expect(sibling.sidebarRows.stashes.map(\.index) == [0])
        #expect(store.revealedSidebarStash(store.sidebarRows) == nil)
        #expect(store.stickyNotice == notice)

        store.perform(action)
        #expect(store.selection == .stash(original.sha))
        try #require(await waitUntil("the hidden recovery detail loads") { store.stashContents != nil })
        #expect(store.stickyNotice == notice)
        #expect(store.sidebarRows.stashes.map(\.index) == [0])
        #expect(sibling.sidebarRows.stashes.map(\.index) == [0])
        #expect(store.revealedSidebarStash(store.sidebarRows) == current)
        #expect(sibling.revealedSidebarStash(sibling.sidebarRows) == nil)
        #expect(sibling.selection == .workingCopy)

        store.sidebarFilter = "replaced by gitter"
        #expect(store.sidebarRows.matchCount == 0)
        #expect(store.revealedSidebarStash(store.sidebarRows) == current)
        store.selectFromSidebar(.workingCopy)
        store.selectFromSidebar(.stash(original.sha))
        #expect(store.revealedSidebarStash(store.sidebarRows) == nil)
        store.sidebarFilter = ""
        #expect(store.stashList(store.sidebarRows).rows.map(\.index) == [0])
        #expect(store.hiddenStashSHAs == [original.sha])
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func aHiddenStashCanStillBeAppliedOrUndone(_ useUndo: Bool) async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "edited\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }

        store.requestDiscardAllUnstaged()
        try #require(await waitUntil("discard confirmation is ready") { store.activeSheet != nil })
        guard case .discard(let model) = store.activeSheet else {
            Issue.record("Expected a discard confirmation")
            return
        }
        store.confirmDiscard(model)
        await waitUntilIdle(store)
        let notice = try #require(store.stickyNotice)
        let undo = try #require(notice.actions.first)
        guard case .undoDiscard = undo else {
            Issue.record("Expected the original Undo Discard action")
            return
        }
        let stash = try #require(store.stashes.first)
        let reflogURL = repo.url.appending(path: ".git/logs/refs/stash")
        let indexURL = repo.url.appending(path: ".git/index")
        let fileURL = repo.url.appending(path: "f")
        let reflog = try Data(contentsOf: reflogURL)
        let index = try Data(contentsOf: indexURL)
        let file = try Data(contentsOf: fileURL)
        try #require(!reflog.isEmpty && !index.isEmpty && file == Data("base\n".utf8))

        try #require(store.setStashHidden(true, sha: stash.sha))
        #expect(store.sidebarRows.stashes.isEmpty)
        #expect(store.stickyNotice == notice)
        #expect(try Data(contentsOf: reflogURL) == reflog)
        #expect(try Data(contentsOf: indexURL) == index)
        #expect(try Data(contentsOf: fileURL) == file)

        try #require(store.setStashHidden(false, sha: stash.sha))
        #expect(store.sidebarRows.stashes == [stash])
        #expect(store.stickyNotice == notice)
        #expect(try Data(contentsOf: reflogURL) == reflog)
        #expect(try Data(contentsOf: indexURL) == index)
        #expect(try Data(contentsOf: fileURL) == file)

        try #require(store.setStashHidden(true, sha: stash.sha))
        store.perform(useUndo ? undo : .applyStash(stash))
        await waitUntilIdle(store)
        #expect(store.lastError == nil)
        #expect(store.stickyNotice != notice)
        #expect(try Data(contentsOf: fileURL) == Data("edited\n".utf8))
        #expect(try Data(contentsOf: reflogURL) == reflog)
        #expect(store.stashes.map(\.sha) == [stash.sha])
        #expect(store.sidebarRows.stashes.isEmpty)
    }
}
