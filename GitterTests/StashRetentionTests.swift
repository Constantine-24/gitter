import Foundation
import GitCore
import Testing

@testable import Gitter

/// A second worktree changes the shared reflog at the boundary of a real apply.
@MainActor @Suite struct StashRetentionTests {
    enum Change: CaseIterable { case move, duplicate, removeBefore, removeAfter, unreadableAfter }

    @Test(.timeLimit(.minutes(10)), arguments: Change.allCases)
    func applyFollowsTheCapturedObjectAndReportsTheObservedList(_ change: Change) async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a", "base\n", "first")
        try repo.write("a", "selected\n")
        try repo.git("stash", "push", "-m", "selected")
        let linked = repo.directory.appending(path: "linked")
        try repo.git("worktree", "add", "--detach", linked.path, "HEAD")
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        let selected = try #require(store.stashes.first)
        let offer = Notice(text: "Saved.", actions: [.applyStash(selected)])
        store.showStickyNotice(offer)
        let expected = Recorded([selected.sha])
        backend.hook(.apply) {
            try Data("neighbour\n".utf8).write(to: linked.appending(path: "a"))
            try repo.git("-C", linked.path, "stash", "push", "-m", "neighbour")
            let neighbour = try repo.git("-C", linked.path, "rev-parse", "refs/stash").trimmingCharacters(in: .newlines)
            if change == .duplicate {
                try repo.git("-C", linked.path, "stash", "store", "-m", "duplicate", selected.sha)
                expected.set([selected.sha, neighbour, selected.sha])
            } else if change == .removeBefore {
                try repo.git("-C", linked.path, "stash", "drop", "stash@{1}")
                expected.set([neighbour])
            } else {
                expected.set([neighbour, selected.sha])
            }
        }
        backend.hook(.apply, .after) {
            if change == .removeAfter {
                try repo.git("-C", linked.path, "stash", "drop", "stash@{1}")
                expected.update { $0.removeLast() }
            } else if change == .unreadableAfter {
                backend.fail(.stashes, with: CocoaError(.fileReadNoPermission))
            }
        }

        store.perform(.applyStash(selected))
        await waitUntilIdle(store)

        let shas = try repo.git("stash", "list", "--format=%H").split(separator: "\n").map(String.init)
        #expect(shas == expected.value)
        #expect(store.stashes.map(\.sha) == shas)
        #expect(backend.calls.filter { $0 == .apply }.count == 1)
        #expect(store.stickyNotice == nil)
        #expect(try String(contentsOf: repo.url.appending(path: "a"), encoding: .utf8)
            == (change == .removeBefore ? "base\n" : "selected\n"))
        if change == .removeBefore {
            #expect(store.lastError == StashWording.offeredStashGone)
        } else {
            let listed: Bool? = change == .unreadableAfter ? nil : change != .removeAfter
            #expect(store.lastError == nil)
            #expect(store.notice?.text == StashWording.applyOutcome(.applied, of: selected, listed: listed))
        }
    }
}
