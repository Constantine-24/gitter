import Foundation
import Testing

@testable import GitCore

@Suite struct PullReviewTests {
    enum Mode: CaseIterable {
        case merge, rebase

        func apply(_ review: PullReview, using backend: CLIGitBackend) async throws {
            switch self {
            case .merge: _ = try await backend.mergePull(review, at: review.root)
            case .rebase: _ = try await backend.rebasePull(review, at: review.root)
            }
        }
    }

    private func review(in repo: TestRepo) async throws -> PullReview {
        try await repo.git(["branch", "--set-upstream-to=feature", "main"])
        let backend = CLIGitBackend()
        return try await backend.pullReview(in: backend.snapshot(at: repo.root))
    }

    @Test(arguments: Mode.allCases)
    func movingUpstreamAfterTheLastReadCannotChangeTheOperand(_ mode: Mode) async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        let review = try await review(in: repo)
        #expect(review.branch.ref == "refs/heads/main" && review.upstream.ref == "refs/heads/feature")
        #expect(review.ahead == 1 && review.behind == 1)
        try await repo.git(["branch", "unrelated", "HEAD"])
        try repo.writeExecutable(".git/git-moving", """
            #!/bin/sh
            set -e
            case "$1" in merge|rebase) /usr/bin/git update-ref refs/heads/feature HEAD ;; esac
            exec /usr/bin/git "$@"

            """)
        let log = RecordingLog()
        let backend = CLIGitBackend(gitPath: repo.root.appending(path: ".git/git-moving").path, commandLog: log)
        try await mode.apply(review, using: backend)

        let writes = log.all.filter { ["merge", "rebase"].contains($0.arguments.first ?? "") }
        #expect(writes.count == 1 && writes.first?.arguments.last == review.upstream.id)
        #expect(try await repo.revParse("feature") == review.branch.id)
        #expect(try await repo.revParse(mode == .merge ? "HEAD^2" : "HEAD^") == review.upstream.id)
    }

    enum Change: CaseIterable { case siblingDuringRead, localTipDuringRead, localUpstream, readFailure }

    @Test(arguments: Mode.allCases, Change.allCases)
    func aFailedVerificationStartsNoIntegration(_ mode: Mode, _ change: Change) async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        let review = try await review(in: repo)
        let linked = repo.root.deletingLastPathComponent().appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: linked) }
        let beforeRead: String
        let expected: PullReviewError
        switch change {
        case .siblingDuringRead:
            try await repo.git(["branch", "sibling"])
            try await repo.git(["branch", "--set-upstream-to=feature", "sibling"])
            beforeRead = """
                if [ "$1" = for-each-ref ] && [ "$5" = refs/heads/feature ]; then
                    /usr/bin/git switch --quiet sibling
                fi
                """
            expected = .branchChanged(reviewed: "main", current: "sibling")
        case .localTipDuringRead:
            beforeRead = """
                if [ "$1" = for-each-ref ] && [ "$5" = refs/heads/feature ]; then
                    /usr/bin/git commit --quiet --amend -m replacement
                fi
                """
            expected = .tipsChanged
        case .localUpstream:
            try await repo.git(["worktree", "add", linked.path, "feature"])
            try await repo.git(["-C", linked.path, "commit", "--amend", "-m", "replacement"])
            #expect(try await repo.git(["rev-list", "--left-right", "--count", "HEAD...feature"]) == Data("1\t1\n".utf8))
            beforeRead = ""
            expected = .tipsChanged
        case .readFailure:
            beforeRead = #"if [ "$1" = for-each-ref ] && [ "$5" = refs/heads/feature ]; then exit 128; fi"#
            expected = .unreadable
        }
        try repo.writeExecutable(".git/git-verifying", """
            #!/bin/sh
            set -e
            \(beforeRead)
            exec /usr/bin/git "$@"

            """)
        let log = RecordingLog()
        let backend = CLIGitBackend(gitPath: repo.root.appending(path: ".git/git-verifying").path, commandLog: log)
        await #expect(throws: expected) { try await mode.apply(review, using: backend) }
        #expect(log.all.allSatisfy { !["merge", "rebase"].contains($0.arguments.first ?? "") })
        if change == .localTipDuringRead {
            #expect(try await repo.headSha() != review.branch.id)
        } else {
            #expect(try await repo.headSha() == review.branch.id)
        }
    }

    @Test(arguments: Mode.allCases) func anAnnotatedTrackingRefUsesItsCommitAndAMissingRefCannotBeShadowed(_ mode: Mode) async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        try await repo.git(["remote", "add", "origin", repo.root.path])
        try await repo.git(["tag", "-a", "-m", "annotation", "annotated", "feature"])
        let ref = "refs/remotes/origin/main"
        try await repo.git(["update-ref", ref, "refs/tags/annotated"])
        try await repo.git(["branch", "--set-upstream-to=origin/main"])
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        let review = try await backend.pullReview(in: backend.snapshot(at: repo.root))
        #expect(review.upstream.id == (try await repo.revParse("annotated")))
        #expect(review.upstreamCommit == (try await repo.revParse("feature")))
        #expect(review.upstream.id != review.upstreamCommit)
        try await repo.git(["tag", ref, "feature"])
        try await repo.git(["update-ref", "-d", ref])
        await #expect(throws: PullReviewError.tipsChanged) { try await backend.mergePull(review, at: repo.root) }
        try await repo.git(["tag", "-a", "-m", "new annotation", "second", "feature"])
        try await repo.git(["update-ref", ref, "refs/tags/second"])
        #expect(try await repo.revParse(ref + "^{commit}") == review.upstreamCommit)
        #expect(review.mismatch(in: try await backend.snapshot(at: repo.root)) == .tipsChanged)
        await #expect(throws: PullReviewError.tipsChanged) { try await mode.apply(review, using: backend) }
        try await repo.git(["update-ref", ref, review.upstream.id])
        try await mode.apply(review, using: backend)
        #expect(log.all.filter { ["merge", "rebase"].contains($0.arguments.first ?? "") }.map { $0.arguments.last } == [review.upstreamCommit])
        #expect(try await repo.revParse(mode == .merge ? "HEAD^2" : "HEAD^") == review.upstreamCommit)
    }

    enum CheckoutReplacement: CaseIterable { case entireCheckout, adminOnly }

    @Test(arguments: CheckoutReplacement.allCases)
    func anotherCheckoutAtTheSamePathCannotUseTheReview(_ change: CheckoutReplacement) async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        let approved = try await review(in: repo)
        let original = change == .entireCheckout ? repo.root : repo.root.appending(path: ".git")
        let saved = repo.root.deletingLastPathComponent().appending(path: UUID().uuidString)
        try FileManager.default.moveItem(at: original, to: saved)
        defer { try? FileManager.default.removeItem(at: saved) }
        try FileManager.default.copyItem(at: saved, to: original)
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        #expect(approved.mismatch(in: try await backend.snapshot(at: repo.root)) == .checkoutChanged)
        await #expect(throws: PullReviewError.checkoutChanged) { try await backend.mergePull(approved, at: repo.root) }
        #expect(log.all.allSatisfy { $0.arguments.first != "merge" })
        #expect(try await repo.headSha() == approved.branch.id)
    }

    @Test func deepeningACloneChangesTheReviewWithItsTipsUnchanged() async throws {
        let source = try await TestRepo.makeDiverged()
        defer { source.cleanUp() }
        try await source.git(["commit", "--allow-empty", "-m", "more local history"])
        let clone = TestRepo(root: source.root.deletingLastPathComponent().appending(path: UUID().uuidString))
        defer { clone.cleanUp() }
        try await source.git(["clone", "--depth=1", "--no-single-branch", source.root.absoluteString, clone.root.path])
        try await clone.git(["branch", "--set-upstream-to=origin/feature"])
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        let approved = try await backend.pullReview(in: backend.snapshot(at: clone.root))
        try await clone.git(["fetch", "--unshallow"])
        let current = try await backend.snapshot(at: clone.root)
        let fresh = try await backend.pullReview(in: current)
        #expect(fresh.branch == approved.branch && fresh.upstream == approved.upstream)
        #expect(fresh.ahead != approved.ahead)
        #expect(approved.mismatch(in: current) == .historyChanged)
        await #expect(throws: PullReviewError.historyChanged) { try await backend.rebasePull(approved, at: clone.root) }
        #expect(log.all.allSatisfy { $0.arguments.first != "rebase" })
    }

    @Test(arguments: [false, true]) func changedReplacementContentInvalidatesEqualTipsAndCounts(_ enableExisting: Bool) async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        try await repo.git(["branch", "--set-upstream-to=feature"])
        try await repo.git(["switch", "-c", "alternative", "feature"])
        try repo.write("a.txt", "replacement contents\n")
        try await repo.git(["commit", "-am", "substitute", "--amend"])
        try await repo.git(["switch", "main"])
        if enableExisting {
            try await repo.git(["config", "core.useReplaceRefs", "false"])
            try await repo.git(["replace", "feature", "alternative"])
        }
        let approved = try await review(in: repo)
        if enableExisting { try await repo.git(["config", "core.useReplaceRefs", "true"]) }
        else { try await repo.git(["replace", "feature", "alternative"]) }
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        let current = try await backend.snapshot(at: repo.root)
        let fresh = try await backend.pullReview(in: current)
        #expect(fresh.branch == approved.branch && fresh.upstream == approved.upstream)
        #expect(fresh.ahead == approved.ahead && fresh.behind == approved.behind)
        #expect(approved.mismatch(in: current) == .historyChanged)
        await #expect(throws: PullReviewError.historyChanged) { try await backend.mergePull(approved, at: repo.root) }
        #expect(log.all.allSatisfy { $0.arguments.first != "merge" })
    }

    @Test func aLiteralReplacementCharacterCanBeReviewedWithoutAcceptingInvalidRefBytes() async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        // Reftable preserves arbitrary ref bytes on macOS. Loose refs cannot use invalid filesystem bytes.
        try await repo.git(["refs", "migrate", "--ref-format=reftable"])
        try await repo.git(["config", "core.precomposeUnicode", "false"])
        let name = "topic\u{fffd}"
        try await repo.git(["branch", name, "feature"])
        try await repo.git(["branch", "--set-upstream-to=" + name])
        _ = try await ProcessRunner().run("/bin/sh",
            ["-c", #"/usr/bin/git branch "$(printf 'topic\377')" main"#], cwd: repo.root)
        let backend = CLIGitBackend()
        let approved = try await backend.pullReview(in: backend.snapshot(at: repo.root))
        try await backend.verifyPull(approved, at: repo.root)
        _ = try await ProcessRunner().run("/bin/sh",
            ["-c", #"/usr/bin/git branch --set-upstream-to="$(printf 'topic\377')""#], cwd: repo.root)
        let invalid = try await backend.snapshot(at: repo.root)
        #expect(approved.mismatch(in: invalid) != nil)
        await #expect(throws: PullReviewError.self) { try await backend.pullReview(in: invalid) }
        await #expect(throws: PullReviewError.self) { try await backend.mergePull(approved, at: repo.root) }
    }

    // Foundation's Process converts non-ASCII argv to filesystem spelling on macOS.
    // Emit each Git name from octal bytes inside sh so the fixture actually has two refs.
    private func configureTwins(_ repo: TestRepo, twinTip: String) async throws {
        try await repo.git(["refs", "migrate", "--ref-format=reftable"])
        try await repo.git(["config", "core.precomposeUnicode", "false"])
        try repo.writeExecutable(".git/twins", #"""
            #!/bin/sh
            set -eu
            first=$(printf 'cafe\314\201')
            twin=$(printf 'caf\303\251')
            /usr/bin/git update-ref "refs/heads/$first" feature
            /usr/bin/git update-ref "refs/heads/$twin" "$1"
            /usr/bin/git branch "--set-upstream-to=$first" main
            """#)
        _ = try await ProcessRunner().run("/bin/sh", [".git/twins", twinTip], cwd: repo.root)
    }

    @Test(arguments: Mode.allCases)
    func canonicallyEquivalentUpstreamsRemainDistinct(_ mode: Mode) async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        try await configureTwins(repo, twinTip: "feature")
        let composed = "caf\u{00e9}"
        let decomposed = "cafe\u{0301}"
        let chosen = "refs/heads/" + decomposed
        let twin = "refs/heads/" + composed
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        let review = try await backend.pullReview(in: backend.snapshot(at: repo.root))
        #expect(review.upstream.ref.utf8.elementsEqual(chosen.utf8))
        _ = try await ProcessRunner().run("/bin/sh",
            ["-c", #"/usr/bin/git branch --set-upstream-to="$(printf 'caf\303\251')" main"#], cwd: repo.root)
        let changed = try await backend.snapshot(at: repo.root)
        #expect(review.mismatch(in: changed) == .upstreamChanged)
        let next = try await backend.pullReview(in: changed)
        #expect(next.upstream.ref.utf8.elementsEqual(twin.utf8))
        #expect(next != review)
        await #expect(throws: PullReviewError.upstreamChanged) { try await mode.apply(review, using: backend) }
        #expect(log.all.allSatisfy { !["merge", "rebase"].contains($0.arguments.first ?? "") })
        #expect(try await repo.headSha() == review.branch.id)
    }

    @Test func aTwinRefCannotSupplyTheReviewedTip() async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        try await configureTwins(repo, twinTip: "main")
        let backend = CLIGitBackend()
        let snapshot = try await backend.snapshot(at: repo.root)
        let review = try await backend.pullReview(in: snapshot)
        #expect(review.upstream.id == (try await repo.revParse("feature")))
        #expect(review.mismatch(in: snapshot) == nil)
        #expect(review.ahead == 1 && review.behind == 1)
    }

    @Test func aComposedCheckedOutNameCanBeVerifiedAndItsTwinCannotAnswerForIt() async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        try await configureTwins(repo, twinTip: "feature")
        try repo.writeExecutable(".git/select-twin", #"""
            #!/bin/sh
            set -eu
            if [ "$1" = composed ]; then name=$(printf 'caf\303\251'); else name=$(printf 'cafe\314\201'); fi
            /usr/bin/git switch --quiet "$name"
            /usr/bin/git branch --set-upstream-to=main
            """#)
        let runner = ProcessRunner()
        _ = try await runner.run("/bin/sh", [".git/select-twin", "composed"], cwd: repo.root)
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        let review = try await backend.pullReview(in: backend.snapshot(at: repo.root))
        #expect(review.branchName.utf8.elementsEqual("caf\u{00e9}".utf8))
        _ = try await runner.run("/bin/sh", [".git/select-twin", "decomposed"], cwd: repo.root)
        let drift = PullReviewError.branchChanged(reviewed: "caf\u{00e9}", current: "cafe\u{0301}")
        #expect(review.mismatch(in: try await backend.snapshot(at: repo.root)) == drift)
        await #expect(throws: drift) { try await backend.mergePull(review, at: repo.root) }
        #expect(log.all.allSatisfy { $0.arguments.first != "merge" })

        _ = try await runner.run("/bin/sh", [".git/select-twin", "composed"], cwd: repo.root)
        let fresh = try await backend.pullReview(in: backend.snapshot(at: repo.root))
        _ = try await backend.mergePull(fresh, at: repo.root)
        #expect(try await repo.revParse("HEAD^2") == fresh.upstreamCommit)
    }

    @Test(arguments: Mode.allCases)
    func replacingAnAnnotatedTrackingObjectInvalidatesItsReviewedCommit(_ mode: Mode) async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        try await repo.git(["remote", "add", "origin", repo.root.path])
        try await repo.git(["tag", "-a", "-m", "reviewed", "original", "feature"])
        try await repo.git(["tag", "-a", "-m", "replacement", "replacement", "main"])
        let ref = "refs/remotes/origin/main"
        try await repo.git(["update-ref", ref, "refs/tags/original"])
        try await repo.git(["branch", "--set-upstream-to=origin/main"])
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        let review = try await backend.pullReview(in: backend.snapshot(at: repo.root))
        try await repo.git(["replace", "refs/tags/original", "refs/tags/replacement"])
        #expect(try await repo.revParse(ref) == review.upstream.id)
        #expect(try await repo.revParse(ref + "^{commit}") != review.upstreamCommit)
        #expect(review.mismatch(in: try await backend.snapshot(at: repo.root)) == .tipsChanged)
        await #expect(throws: PullReviewError.tipsChanged) { try await mode.apply(review, using: backend) }
        #expect(log.all.allSatisfy { !["merge", "rebase"].contains($0.arguments.first ?? "") })
        #expect(try await repo.headSha() == review.branch.id)
    }

    enum Write: CaseIterable { case merge, rebase, stash }

    @Test func duplicateCheckedOutBranchUsesTheCommandWorktree() async throws {
        let outer = try await TestRepo.makeDiverged()
        defer { outer.cleanUp() }
        try await outer.git(["branch", "--set-upstream-to=feature"])
        try await outer.git(["worktree", "add", "--force", "child", "main"])
        let child = TestRepo(root: outer.root.appending(path: "child"))
        let backend = CLIGitBackend()
        let childSnapshot = try await backend.snapshot(at: child.root)
        let childReview = try await backend.pullReview(in: childSnapshot)
        try await backend.verifyPull(childReview, at: child.root)
        do {
            let outerReview = try await backend.pullReview(in: backend.snapshot(at: outer.root))
            try await backend.verifyPull(outerReview, at: outer.root)
        } catch { Issue.record("The other checkout of main must also verify: \(error)") }

        try FileManager.default.moveItem(at: child.root.appending(path: ".git"),
            to: outer.root.appending(path: ".git/saved-child-gitfile"))
        let head = try await outer.headSha()
        let index = try await outer.git(["ls-files", "--stage"])
        let parentFile = try outer.fileContents("a.txt")
        let log = RecordingLog()
        let verified = CLIGitBackend(commandLog: log)
        await #expect(throws: PullReviewError.unreadable) { try await verified.pullReview(in: childSnapshot) }
        let discovered = try await verified.snapshot(at: child.root)
        #expect(childReview.mismatch(in: discovered) == .unreadable)
        await #expect(throws: PullReviewError.unreadable) { try await verified.pullReview(in: discovered) }
        await #expect(throws: PullReviewError.unreadable) { try await verified.mergePull(childReview, at: child.root) }
        #expect(log.all.allSatisfy { $0.arguments.first != "merge" })
        #expect(try await outer.headSha() == head)
        #expect(try await outer.git(["ls-files", "--stage"]) == index)
        #expect(try outer.fileContents("a.txt") == parentFile)
    }

    @Test(arguments: Write.allCases)
    func aVanishedNestedCheckoutCannotIntegrateInItsParent(_ write: Write) async throws {
        let parent = try await TestRepo.makeDiverged()
        defer { parent.cleanUp() }
        try await parent.git(["branch", "--set-upstream-to=feature"])
        try await parent.git(["clone", "--quiet", "--local", ".", "child"])
        let child = TestRepo(root: parent.root.appending(path: "child"))
        try await child.git(["branch", "feature", "origin/feature"])
        let review = try await review(in: child)
        try FileManager.default.moveItem(at: child.root.appending(path: ".git"),
            to: parent.root.appending(path: ".git/child-admin"))
        if write == .stash { try parent.write("a.txt", "parent edit\n") }
        let head = try await parent.headSha()
        let index = try await parent.git(["ls-files", "--stage"])
        let contents = try parent.fileContents("a.txt")
        let childFile = try child.fileContents("a.txt")
        let refs = try await parent.git(["show-ref"])
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        let discovered = try await backend.snapshot(at: child.root)
        #expect(review.mismatch(in: discovered) == .unreadable)
        await #expect(throws: PullReviewError.unreadable) { try await backend.pullReview(in: discovered) }
        await #expect(throws: PullReviewError.unreadable) {
            switch write {
            case .merge: _ = try await backend.mergePull(review, at: child.root)
            case .rebase: _ = try await backend.rebasePull(review, at: child.root)
            case .stash: _ = try await backend.stashAll(message: "test", includeUntracked: false, verifying: review, at: child.root)
            }
        }
        #expect(log.all.allSatisfy { !["merge", "rebase"].contains($0.arguments.first ?? "") && $0.arguments.prefix(2) != ["stash", "push"] })
        #expect(try await parent.headSha() == head)
        #expect(try await parent.git(["ls-files", "--stage"]) == index)
        #expect(try parent.fileContents("a.txt") == contents)
        #expect(try await parent.git(["show-ref"]) == refs)
        #expect(try child.fileContents("a.txt") == childFile)
        let childHead = try await parent.git(["--git-dir=.git/child-admin", "rev-parse", "HEAD"])
        #expect(String(decoding: childHead, as: UTF8.self).trimmingCharacters(in: .newlines) == review.branch.id)
    }

    @Test func preRebaseHookReceivesTheReviewedIDAndCanRefuse() async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        let review = try await review(in: repo)
        try repo.writeExecutable(".git/hooks/pre-rebase", """
            #!/bin/sh
            echo "hook refused $1" >&2
            exit 1

            """)
        do {
            _ = try await CLIGitBackend().rebasePull(review, at: repo.root)
            Issue.record("the rejecting pre-rebase hook should stop integration")
        } catch GitError.commandFailed(_, let stderr) {
            #expect(stderr.contains("hook refused " + review.upstream.id))
        }
        #expect(try await repo.headSha() == review.branch.id)
    }
}
