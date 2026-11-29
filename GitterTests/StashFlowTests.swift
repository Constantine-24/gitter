import Foundation
import GitCore
import Testing

@testable import Gitter

/// Apply results are read back from real working trees and shown through the store.
@MainActor @Suite struct StashFlowTests {

    /// `a.txt` committed, changed and stashed, then given a conflicting commit.
    private static func repoWithAConflictingStash() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        try repo.commit("a.txt", "one\n", "first")
        try repo.write("a.txt", "mine\n")
        try repo.git("stash")
        try repo.commit("a.txt", "theirs\n", "second")
        return repo
    }

    @Test(.timeLimit(.minutes(10))) func anApplyThatConflictsKeepsTheStashAndSaysSo() async throws {
        let repo = try Self.repoWithAConflictingStash()
        defer { repo.remove() }
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let stash = try #require(store.stashes.first)

        store.applyStash(stash)
        await waitUntilIdle(store)

        #expect(store.lastError == StashWording.applyOutcome(.conflicts(["a.txt"]), of: stash))
        #expect(store.stashes.map(\.sha) == [stash.sha])
        let file = try #require(store.snapshot?.status.files.first { $0.path == "a.txt" })
        #expect(store.isUnmerged(file))
    }

    /// A clean apply produces a success notice and retains the entry.
    @Test(.timeLimit(.minutes(10))) func aCleanApplyRetainsTheStash() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "one\n", "first")
        try repo.write("a.txt", "mine\n")
        try repo.git("stash")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let stash = try #require(store.stashes.first)

        store.applyStash(stash)
        await waitUntilIdle(store)

        #expect(store.lastError == nil)
        #expect(store.notice?.text == StashWording.applyOutcome(.applied, of: stash, listed: true))
        #expect(store.stashes.map(\.sha) == [stash.sha])
    }

    @Test(.timeLimit(.minutes(10))) func anUntrackedFileThatCameBackInTheMeantimeIsLeftAlone() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("a.txt", "one\n", "first")
        try repo.write("a.txt", "mine\n")
        try repo.write("u.txt", "from the stash\n")
        try repo.git("stash", "-u")
        try repo.write("u.txt", "made since\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        let stash = try #require(store.stashes.first)

        store.applyStash(stash)
        await waitUntilIdle(store)

        #expect(
            store.lastError
                == StashWording.applyOutcome(.partiallyApplied(untrackedNotRestored: ["u.txt"]), of: stash))
        #expect(store.stashes.map(\.sha) == [stash.sha])
        #expect(try String(contentsOf: repo.url.appending(path: "u.txt"), encoding: .utf8) == "made since\n")
        #expect(try String(contentsOf: repo.url.appending(path: "a.txt"), encoding: .utf8) == "mine\n")
    }

}
