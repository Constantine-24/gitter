import Foundation
import Observation
import Testing

@testable import Gitter

@MainActor @Suite(.leavesTheRealDefaultsAlone)
struct StashVisibilityTests {
    @Test(.timeLimit(.minutes(10)))
    func linkedAndAliasWindowsObserveFullSHAThroughReindexingAndDuplicates() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let windows = TestRegistry()
        defer { windows.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "first\n")
        try repo.git("stash", "push", "-m", "first")
        let linked = repo.directory.appending(path: "linked")
        try repo.git("worktree", "add", "--detach", linked.path, "HEAD")
        let alias = repo.directory.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: linked)
        let commonAlias = repo.directory.appending(path: "common-alias")
        try FileManager.default.createSymbolicLink(at: commonAlias, withDestinationURL: repo.url.appending(path: ".git"))
        let gitDirectory = try #require(RepositoryDirectories.resolve(root: linked)?.gitDirectory)
        try (commonAlias.path + "\n").write(
            to: gitDirectory.appending(path: "commondir"), atomically: true, encoding: .utf8)

        let main = await windows.opened(repo)
        let other = windows.registry.makeStore()
        await open(other, linked)
        let throughAlias = windows.registry.makeStore()
        await open(throughAlias, alias)
        let first = try #require(main.stashes.first)
        #expect(first.index == 0)
        #expect(other.stashes.map(\.sha) == [first.sha])
        #expect(throughAlias.stashes.map(\.sha) == [first.sha])

        let invalidated = Recorded(false)
        withObservationTracking {
            #expect(other.hiddenStashSHAs.isEmpty)
        } onChange: {
            invalidated.set(true)
        }
        let reflogBeforeHide = try repo.git("stash", "list", "--format=%H %gd %gs")
        #expect(main.setStashHidden(true, sha: first.sha))
        #expect(invalidated.value)
        #expect(other.hiddenStashSHAs == [first.sha])
        #expect(throughAlias.hiddenStashSHAs == [first.sha])
        #expect(main.stashes == [first])
        #expect(try repo.git("stash", "list", "--format=%H %gd %gs") == reflogBeforeHide)

        try repo.git("pack-refs", "--all")
        #expect(main.hiddenStashSHAs == [first.sha])
        #expect(other.hiddenStashSHAs == [first.sha])

        try repo.write("f", "second\n")
        try repo.git("stash", "push", "-m", "second")
        await main.refresh()
        await waitUntilIdle(main)
        let second = try #require(main.stashes.first)
        #expect(second.sha != first.sha)
        #expect(main.stashes.last?.index == 1)
        #expect(main.stashes.last?.sha == first.sha)
        #expect(main.hiddenStashSHAs == [first.sha])

        try repo.git("stash", "store", "-m", "first again", first.sha)
        await throughAlias.refresh()
        await waitUntilIdle(throughAlias)
        #expect(throughAlias.stashes.map(\.sha) == [first.sha, second.sha, first.sha])
        #expect(throughAlias.stashes.filter { throughAlias.hiddenStashSHAs.contains($0.sha) }.map(\.index) == [0, 2])

        let reflogBeforeShow = try repo.git("stash", "list", "--format=%H %gd %gs")
        #expect(throughAlias.setStashHidden(false, sha: first.sha))
        #expect(main.hiddenStashSHAs.isEmpty)
        #expect(other.hiddenStashSHAs.isEmpty)
        #expect(throughAlias.hiddenStashSHAs.isEmpty)
        #expect(try repo.git("stash", "list", "--format=%H %gd %gs") == reflogBeforeShow)
    }

    @Test(.timeLimit(.minutes(10)))
    func independentCloneWithSameSHAStaysSeparateAndBothUpdatesSurviveRestart() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "same stash\n")
        try repo.git("stash", "push", "-m", "shared object")
        let clone = repo.directory.appending(path: "clone")
        try repo.git("clone", "--no-hardlinks", repo.url.path, clone.path)
        try repo.git("-C", clone.path, "fetch", repo.url.path, "refs/stash")
        try repo.git("-C", clone.path, "stash", "store", "-m", "same SHA", "FETCH_HEAD")

        let registry = WindowRegistry(defaults: scratch.defaults, recordsOpenList: false)
        let main = registry.makeStore()
        let independent = makeTestStore(on: scratch)
        defer { main.close(); independent.close() }
        await open(main, repo.url)
        await open(independent, clone)
        let sha = try #require(main.stashes.first?.sha)
        #expect(independent.stashes.map(\.sha) == [sha])
        #expect(main.setStashHidden(true, sha: sha))
        #expect(independent.hiddenStashSHAs.isEmpty)
        #expect(independent.setStashHidden(true, sha: sha))

        let restartDefaults = try #require(UserDefaults(suiteName: scratch.suiteName))
        let restarted = WindowRegistry(defaults: restartDefaults, recordsOpenList: false)
        let reopenedMain = restarted.makeStore()
        let reopenedClone = restarted.makeStore()
        defer { reopenedMain.close(); reopenedClone.close() }
        await open(reopenedMain, repo.url)
        await open(reopenedClone, clone)
        #expect(reopenedMain.hiddenStashSHAs == [sha])
        #expect(reopenedClone.hiddenStashSHAs == [sha])
        #expect(reopenedClone.setStashHidden(false, sha: sha))
        #expect(reopenedMain.hiddenStashSHAs == [sha])
        #expect(reopenedClone.hiddenStashSHAs.isEmpty)
    }

    @Test(.timeLimit(.minutes(10)))
    func gitfilePreservesTrailingSpaceInTheDirectoryName() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let windows = TestRegistry()
        defer { windows.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "saved\n")
        try repo.git("stash", "push", "-m", "first")
        let metadata = repo.directory.appending(path: "metadata")
        try repo.git("init", "--separate-git-dir", metadata.path)
        let clone = repo.directory.appending(path: "clone")
        let spacedMetadata = repo.directory.appending(path: "metadata ")
        try repo.git("clone", "--no-hardlinks", "--separate-git-dir", spacedMetadata.path, repo.url.path, clone.path)
        try repo.git("-C", clone.path, "fetch", repo.url.path, "refs/stash")
        try repo.git("-C", clone.path, "stash", "store", "-m", "second", "FETCH_HEAD")
        let gitfile = clone.appending(path: ".git")
        try "gitdir: ../metadata \n".write(to: gitfile, atomically: true, encoding: .utf8)
        #expect(try repo.git("-C", clone.path, "rev-parse", "--path-format=absolute", "--git-common-dir")
            .hasSuffix("/metadata \n"))

        let main = await windows.opened(repo)
        let other = windows.registry.makeStore()
        await open(other, clone)
        let sha = try #require(main.stashes.first?.sha)
        #expect(other.stashes.map(\.sha) == [sha])
        #expect(main.setStashHidden(true, sha: sha))
        #expect(other.hiddenStashSHAs.isEmpty)
        try "gitdir: ../metadata \r\n\r\n".write(to: gitfile, atomically: true, encoding: .utf8)
        #expect(try repo.git("-C", clone.path, "rev-parse", "--path-format=absolute", "--git-common-dir")
            .hasSuffix("/metadata \n"))
        #expect(other.stashVisibilityContext == nil)
        await other.refresh()
        await waitUntilIdle(other)
        #expect(other.setStashHidden(true, sha: sha))
        #expect(main.setStashHidden(false, sha: sha))
        #expect(main.hiddenStashSHAs.isEmpty)
        #expect(other.hiddenStashSHAs == [sha])
    }

    @Test(.timeLimit(.minutes(10)))
    func openWindowFollowsRetargetedGitfileAndRefusesDamagedGitfile() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let windows = TestRegistry()
        defer { windows.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "saved\n")
        try repo.git("stash", "push", "-m", "first")
        let clone = repo.directory.appending(path: "clone")
        try repo.git("clone", "--no-hardlinks", repo.url.path, clone.path)
        try repo.git("-C", clone.path, "fetch", repo.url.path, "refs/stash")
        try repo.git("-C", clone.path, "stash", "store", "-m", "second", "FETCH_HEAD")

        let checkout = repo.directory.appending(path: "retargeted")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try "base\n".write(to: checkout.appending(path: "f"), atomically: true, encoding: .utf8)
        let gitfile = checkout.appending(path: ".git")
        try "gitdir: ../repo/.git\n".write(to: gitfile, atomically: true, encoding: .utf8)
        let main = await windows.opened(repo)
        let other = windows.registry.makeStore()
        await open(other, clone)
        let backend = TestBackend()
        let current = windows.registry.makeStore(backend: backend)
        await open(current, checkout)
        let first = try #require(main.stashes.first)
        let second = try #require(other.stashes.first)
        #expect(second.sha == first.sha)
        #expect(second.reflogSubject != first.reflogSubject)
        #expect(current.stashes == [first])
        #expect(current.stashVisibilityContext != nil)
        #expect(main.setStashHidden(true, sha: first.sha))
        #expect(current.hiddenStashSHAs == [first.sha])
        #expect(other.hiddenStashSHAs.isEmpty)
        #expect(main.setStashHidden(false, sha: first.sha))
        let oldRows = current.sidebarRows
        let oldMenu = try #require(oldRows.stashVisibilityAction(sha: first.sha))

        let retargeted = "gitdir: ../clone/.git\n"
        let beforeRetarget = DefaultsDomainSnapshot.read(windows.scratch.suiteName)
        try retargeted.write(to: gitfile, atomically: true, encoding: .utf8)
        #expect(current.stashes == [first])
        #expect(current.hiddenStashSHAs.isEmpty)
        #expect(current.stashVisibilityContext == nil)
        #expect(!current.setStashHidden(!oldMenu.hidden, sha: oldMenu.sha, in: oldMenu.context))
        #expect(main.hiddenStashSHAs.isEmpty)
        #expect(other.hiddenStashSHAs.isEmpty)
        expectUnchanged(beforeRetarget, DefaultsDomainSnapshot.read(windows.scratch.suiteName))
        #expect(other.setStashHidden(false, sha: second.sha))
        await current.refresh()
        await waitUntilIdle(current)
        #expect(current.stashes == [second])
        #expect(current.stashVisibilityContext != nil)
        #expect(current.hiddenStashSHAs.isEmpty)
        let beforeOldMenu = DefaultsDomainSnapshot.read(windows.scratch.suiteName)
        let delayedMenu = try #require(oldRows.stashVisibilityAction(sha: first.sha))
        #expect(!current.setStashHidden(!delayedMenu.hidden, sha: delayedMenu.sha, in: delayedMenu.context))
        #expect(main.hiddenStashSHAs.isEmpty)
        #expect(other.hiddenStashSHAs.isEmpty)
        expectUnchanged(beforeOldMenu, DefaultsDomainSnapshot.read(windows.scratch.suiteName))
        let newMenu = try #require(current.sidebarRows.stashVisibilityAction(sha: second.sha))
        #expect(current.setStashHidden(!newMenu.hidden, sha: newMenu.sha, in: newMenu.context))
        #expect(other.hiddenStashSHAs == [second.sha])
        #expect(main.hiddenStashSHAs.isEmpty)
        #expect(current.hiddenStashSHAs == [second.sha])

        let before = DefaultsDomainSnapshot.read(windows.scratch.suiteName)
        try "gitdir: ../missing/.git\n".write(to: gitfile, atomically: true, encoding: .utf8)
        #expect(current.stashes == [second])
        #expect(current.stashVisibilityContext == nil)
        #expect(current.hiddenStashSHAs.isEmpty)
        #expect(!current.setStashHidden(true, sha: second.sha))
        #expect(!current.setStashHidden(false, sha: second.sha))

        try retargeted.write(to: gitfile, atomically: true, encoding: .utf8)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: gitfile.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: gitfile.path) }
            #expect(!FileManager.default.isReadableFile(atPath: gitfile.path))
            #expect(current.stashes == [second])
            #expect(current.stashVisibilityContext == nil)
            #expect(current.hiddenStashSHAs.isEmpty)
            #expect(!current.setStashHidden(false, sha: second.sha))
            #expect(!current.setStashHidden(true, sha: second.sha))
        }
        #expect(main.hiddenStashSHAs.isEmpty)
        #expect(other.hiddenStashSHAs == [second.sha])
        expectUnchanged(before, DefaultsDomainSnapshot.read(windows.scratch.suiteName))

        let retargetOnNextRead = Recorded(true)
        backend.hook(.snapshot) {
            if retargetOnNextRead.value {
                retargetOnNextRead.set(false)
                try "gitdir: ../repo/.git\n".write(to: gitfile, atomically: true, encoding: .utf8)
            }
        }
        let holdAfterNextRead = Recorded(true)
        backend.hook(.snapshot, .after) { [weak backend] in
            if holdAfterNextRead.value {
                holdAfterNextRead.set(false)
                _ = backend?.hold(.snapshot)
            }
        }
        defer {
            backend.releaseAll()
            await waitUntilIdle(current)
        }
        try #require(await current.refreshWithFailure() == nil)
        #expect(!retargetOnNextRead.value)
        #expect(current.stashes == [first])
        #expect(current.stashVisibilityContext == nil)
        try retargeted.write(to: gitfile, atomically: true, encoding: .utf8)
        #expect(current.stashVisibilityContext == nil)
    }

    enum RewrittenPointer: CaseIterable {
        case atomicGitfile, linkedCommonDirectory, symlinkedGitfile
    }

    @Test(.timeLimit(.minutes(10)), arguments: RewrittenPointer.allCases)
    func aPointerRestoredDuringTheReadCannotAttributeAnotherRepositorysStashes(_ pointer: RewrittenPointer) async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let windows = TestRegistry()
        defer { windows.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "saved\n")
        try repo.git("stash", "push", "-m", "original")
        let clone = repo.directory.appending(path: "clone")
        try repo.git("clone", "--no-hardlinks", repo.url.path, clone.path)
        try repo.git("-C", clone.path, "fetch", repo.url.path, "refs/stash")
        try repo.git("-C", clone.path, "stash", "store", "-m", "other", "FETCH_HEAD")

        let checkout = repo.directory.appending(path: "retargeted")
        let marker: URL
        let original: String
        let retargeted: String
        if pointer == .linkedCommonDirectory {
            try repo.git("worktree", "add", "--detach", checkout.path, "HEAD")
            let admin = try #require(RepositoryDirectories.resolve(root: checkout)?.gitDirectory)
            marker = admin.appending(path: "commondir")
            original = "../..\n"
            retargeted = clone.appending(path: ".git").path + "\n"
        } else {
            try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
            try "base\n".write(to: checkout.appending(path: "f"), atomically: true, encoding: .utf8)
            let gitfile = checkout.appending(path: ".git")
            marker = pointer == .symlinkedGitfile ? repo.directory.appending(path: "gitdir-marker") : gitfile
            original = "gitdir: ../repo/.git\n"
            retargeted = "gitdir: ../clone/.git\n"
            try original.write(to: marker, atomically: true, encoding: .utf8)
            if pointer == .symlinkedGitfile {
                try FileManager.default.createSymbolicLink(at: gitfile, withDestinationURL: marker)
            }
        }

        let main = await windows.opened(repo)
        let other = windows.registry.makeStore()
        await open(other, clone)
        let backend = TestBackend()
        let current = windows.registry.makeStore(backend: backend)
        await open(current, checkout)
        let first = try #require(main.stashes.first)
        let second = try #require(other.stashes.first)
        #expect(first.sha == second.sha)
        #expect(first.reflogSubject != second.reflogSubject)
        #expect(current.stashes == [first])
        let originalAction = try #require(current.sidebarRows.stashVisibilityAction(sha: first.sha))
        let before = DefaultsDomainSnapshot.read(windows.scratch.suiteName)

        let changed = Recorded(false)
        let restored = Recorded(false)
        backend.hook(.snapshot) {
            if !changed.value {
                try retargeted.write(to: marker, atomically: pointer == .atomicGitfile, encoding: .utf8)
                changed.set(true)
            }
        }
        backend.hook(.snapshot, .after) { [weak backend] in
            if !restored.value {
                try original.write(to: marker, atomically: pointer == .atomicGitfile, encoding: .utf8)
                restored.set(true)
                _ = backend?.hold(.snapshot)
            }
        }
        defer {
            backend.releaseAll()
            await waitUntilIdle(current)
        }
        try #require(await current.refreshWithFailure() == nil)
        try #require(changed.value && restored.value)
        #expect(try String(contentsOf: marker, encoding: .utf8) == original)
        #expect(current.stashes == [second])
        #expect(current.stashVisibilityContext == nil)
        #expect(current.sidebarRows.stashVisibilityAction(sha: second.sha) == nil)
        #expect(!current.setStashHidden(true, sha: second.sha, in: originalAction.context))
        #expect(main.hiddenStashSHAs.isEmpty)
        #expect(other.hiddenStashSHAs.isEmpty)
        expectUnchanged(before, DefaultsDomainSnapshot.read(windows.scratch.suiteName))

        backend.releaseAll()
        try #require(await current.refreshWithFailure() == nil)
        #expect(current.stashes == [first])
        let fresh = try #require(current.sidebarRows.stashVisibilityAction(sha: first.sha))
        #expect(current.setStashHidden(true, sha: fresh.sha, in: fresh.context))
        #expect(main.hiddenStashSHAs == [first.sha])
        #expect(other.hiddenStashSHAs.isEmpty)
    }

    @Test(.timeLimit(.minutes(10)))
    func aStashRemovedOutsideGitterLeavesNoHiddenRow() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "first\n")
        try repo.git("stash", "push", "-m", "first")
        let (store, cleanup) = await openedTestStore(repo)
        defer { store.close(); cleanup() }
        let sha = try #require(store.stashes.first?.sha)
        #expect(!store.setStashHidden(true, sha: String(sha.prefix(7))))
        #expect(store.setStashHidden(true, sha: sha))
        #expect(store.hiddenStashSHAs == [sha])

        try repo.write("f", "second\n")
        try repo.git("stash", "push", "-m", "second")
        try repo.git("stash", "drop", "stash@{1}")
        await store.refresh()
        await waitUntilIdle(store)
        #expect(store.stashes.map(\.message) == ["second"])
        #expect(store.hiddenStashSHAs.isEmpty)
        #expect(!store.setStashHidden(false, sha: sha))
    }

    enum Damage: CaseIterable {
        case missing, empty, unreadable, invalidUTF8, byteOrderMark, missingTarget, ordinaryDirectory, multiline
        case danglingLink
    }

    @Test(.timeLimit(.minutes(10)), arguments: Damage.allCases)
    func unavailableLinkedCommonDirectoryShowsTheRawListAndRefusesChanges(_ damage: Damage) async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let windows = TestRegistry()
        defer { windows.remove() }
        try repo.commit("f", "base\n", "base")
        try repo.write("f", "first\n")
        try repo.git("stash", "push", "-m", "first")
        let linked = repo.directory.appending(path: "linked")
        try repo.git("worktree", "add", "--detach", linked.path, "HEAD")
        let main = await windows.opened(repo)
        let other = windows.registry.makeStore()
        await open(other, linked)
        let original = try #require(other.stashes.first)
        #expect(main.setStashHidden(true, sha: original.sha))
        #expect(other.hiddenStashSHAs == [original.sha])

        let gitDirectory = try #require(other.directories?.gitDirectory)
        let commondir = gitDirectory.appending(path: "commondir")
        let before = DefaultsDomainSnapshot.read(windows.scratch.suiteName)
        defer {
            if damage == .unreadable {
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: commondir.path)
            }
        }
        switch damage {
        case .missing:
            try FileManager.default.removeItem(at: commondir)
        case .empty:
            try Data().write(to: commondir)
        case .unreadable:
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: commondir.path)
            #expect(!FileManager.default.isReadableFile(atPath: commondir.path))
        case .invalidUTF8:
            try Data([0xff]).write(to: commondir)
        case .byteOrderMark:
            try (Data([0xef, 0xbb, 0xbf]) + Data("../..\n".utf8)).write(to: commondir)
        case .missingTarget:
            try "../missing\n".write(to: commondir, atomically: true, encoding: .utf8)
        case .ordinaryDirectory:
            try repo.directory.path.write(to: commondir, atomically: true, encoding: .utf8)
        case .multiline:
            try "../..\nnot a Git path\n".write(to: commondir, atomically: true, encoding: .utf8)
        case .danglingLink:
            try FileManager.default.removeItem(at: commondir)
            try FileManager.default.createSymbolicLink(
                at: commondir, withDestinationURL: gitDirectory.appending(path: "missing"))
        }
        #expect(other.stashes == [original])
        #expect(other.stashVisibilityContext == nil)
        #expect(other.hiddenStashSHAs.isEmpty)
        #expect(!other.setStashHidden(false, sha: original.sha))
        #expect(!other.setStashHidden(true, sha: original.sha))
        #expect(main.hiddenStashSHAs == [original.sha])
        expectUnchanged(before, DefaultsDomainSnapshot.read(windows.scratch.suiteName))
    }
}

extension RepositoryStore {
    @discardableResult
    func setStashHidden(_ hidden: Bool, sha: String) -> Bool {
        guard let context = stashVisibilityContext else { return false }
        return setStashHidden(hidden, sha: sha, in: context)
    }
}
