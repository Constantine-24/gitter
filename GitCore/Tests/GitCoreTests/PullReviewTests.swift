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

    @Test func anAnnotatedTrackingRefUsesItsCommitAndAMissingRefCannotBeShadowed() async throws {
        let repo = try await TestRepo.makeDiverged()
        defer { repo.cleanUp() }
        try await repo.git(["remote", "add", "origin", repo.root.path])
        try await repo.git(["tag", "-a", "-m", "annotation", "annotated", "feature"])
        let ref = "refs/remotes/origin/main"
        try await repo.git(["update-ref", ref, "refs/tags/annotated"])
        try await repo.git(["branch", "--set-upstream-to=origin/main"])
        let backend = CLIGitBackend()
        let review = try await backend.pullReview(in: backend.snapshot(at: repo.root))
        #expect(review.upstream.id == (try await repo.revParse("annotated")))
        #expect(review.upstreamCommit == (try await repo.revParse("feature")))
        #expect(review.upstream.id != review.upstreamCommit)
        try await repo.git(["tag", ref, "feature"])
        try await repo.git(["update-ref", "-d", ref])
        await #expect(throws: PullReviewError.tipsChanged) { try await backend.mergePull(review, at: repo.root) }
        try await repo.git(["update-ref", ref, review.upstream.id])
        _ = try await backend.mergePull(review, at: repo.root)
        #expect(try await repo.revParse("HEAD^2") == review.upstreamCommit)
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
