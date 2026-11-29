import Foundation
import GitCore
import Testing

@testable import Gitter

/// A second worktree changes the shared reflog at the boundary of a real apply.
@MainActor @Suite struct StashRetentionTests {
    @Test(.timeLimit(.minutes(10)), arguments: ["tip", "list"])
    func discardReportsAnUnconfirmedFilingBeforeChangingTheFile(_ read: String) async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "local\n")
        let wrapper = repo.url.appending(path: ".git/git-fail-ack")
        let command = read == "tip" ? #"[ "$1" = rev-parse ] && [ "$4" = refs/stash ]"# : #"[ "$1" = stash ] && [ "$2" = list ]"#
        try """
            #!/bin/sh
            if [ "$1" = stash ] && [ "$2" = store ]; then
                /usr/bin/git "$@" && touch .git/filed
                exit $?
            fi
            if [ -f .git/filed ] && \(command); then echo ack-failed >&2; exit 128; fi
            exec /usr/bin/git "$@"

            """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        let failingDiscard = CLIGitBackend(gitPath: wrapper.path)
        let backend = TestBackend()
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        let expected = try await backend.discardExpectation(tracked: ["f"], includingStaged: false, at: repo.url)
        let request = DiscardRequest.unstaged(paths: ["f"], expected: expected)
        // Only the discard uses the failing executable. Concurrent snapshot reads use normal Git.
        let trasher = store.trasher
        backend.hook(.discard) {
            let error = try await #require(throws: GitError.self) {
                try await failingDiscard.discard(request, trasher: trasher, at: repo.url)
            }
            throw error
        }
        let model = DiscardSheetModel(requests: [request], rows: [], destination: "", isAll: false)
        store.activeSheet = .discard(model)
        store.confirmDiscard(model)
        await waitUntilIdle(store)
        // A later snapshot must be able to read the filed record, including after a watcher event.
        await store.refresh()
        await waitUntilIdle(store)
        let sha = try repo.git("rev-parse", "refs/stash").trimmingCharacters(in: .newlines)
        #expect(store.stashes.map(\.sha) == [sha])
        #expect(try repo.git("show", ":f") == "base\n")
        #expect(try Data(contentsOf: repo.url.appending(path: "f")) == Data("local\n".utf8))
        let text = try #require(store.lastError)
        #expect(text.contains(sha))
        #expect(text.contains(request.recordMessage))
        #expect(text.contains("may have been filed"))
        #expect(text.contains("ack-failed"))
        #expect(text.contains("Nothing was discarded"))
    }

    @Test(.timeLimit(.minutes(10))) func unavailableUndoNamesTheFiledRecordAfterExternalRemoval() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("f", "one\ntwo\nthree\n", "base")
        try repo.write("f", "one\nchanged\nthree\n")
        let wrapper = repo.url.appending(path: ".git/git-fail-after-discard")
        try """
            #!/bin/sh
            if [ "$1" = apply ] && [ "$2" = --reverse ]; then
                /usr/bin/git "$@" && touch .git/discard-applied
                exit $?
            fi
            if [ "$1" = ls-files ] && [ "$2" = -s ] && [ -f .git/discard-applied ]; then exit 1; fi
            exec /usr/bin/git "$@"

            """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        let backend = TestBackend(real: CLIGitBackend(gitPath: wrapper.path))
        let (store, cleanup) = await openedTestStore(repo, backend: backend)
        defer { cleanup() }
        let expected = try await backend.discardExpectation(tracked: ["f"], includingStaged: false, at: repo.url)
        guard case .diffs(let diffs) = expected else { Issue.record("expected a tracked diff"); return }
        let diff = try #require(diffs.first)
        let hunk = try #require(diff.hunks.first)
        let patch = try #require(PatchBuilder.discardPatch(file: diff, hunkIDs: [hunk.id], lineIDs: nil))
        let request = DiscardRequest.lines(path: "f", patch: patch, lineCount: 2, expected: expected)
        let model = DiscardSheetModel(requests: [request], rows: [], destination: "", isAll: false)
        backend.hook(.discard, .after) { try repo.git("stash", "drop", "stash@{0}") }
        store.activeSheet = .discard(model)
        store.confirmDiscard(model)
        await waitUntilIdle(store)
        #expect(try String(contentsOf: repo.url.appending(path: "f"), encoding: .utf8) == "one\ntwo\nthree\n")
        #expect(try repo.git("stash", "list").isEmpty)
        let notice = try #require(store.stickyNotice)
        #expect(notice.actions.isEmpty)
        #expect(notice.text.contains("Gitter filed the copy as \"\(request.recordMessage)\". If it is still listed,"))
    }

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
        let atHide = HiddenReading(store)
        let id = try #require(store.activeLocalMutationID)
        store.setLocalQuitPending(true)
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
            let text = StashWording.applyOutcome(.applied, of: selected, listed: listed)
            if listed == true {
                #expect(store.lastError == nil)
                #expect(store.notice?.text == text)
            } else {
                #expect(store.lastError == text)
                let outcome = try #require(store.localMutationOutcome(for: id))
                #expect(outcome.disposition == .needsAttention)
                #expect(outcome.resultText == text)
                #expect(HiddenEnding.decide(repository: nil, atHide: atHide, now: HiddenReading(store)) == .alert(text))
            }
        }
    }
}
