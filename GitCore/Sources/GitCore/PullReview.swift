import Foundation

/// A diverged Pull's immutable operands and the counts shown for them.
public struct PullReview: Sendable, Hashable {
    public let root: URL
    public let branch: RefTip
    /// The exact configured ref and its raw object, including annotated tags.
    public let upstream: RefTip
    /// The immutable commit passed to Git after verification.
    public let upstreamCommit: String
    public let upstreamName: String
    public let ahead: Int
    public let behind: Int

    public var branchName: String { String(branch.ref.dropFirst("refs/heads/".count)) }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.root == rhs.root && lhs.branch.ref.utf8.elementsEqual(rhs.branch.ref.utf8)
            && lhs.upstream.ref.utf8.elementsEqual(rhs.upstream.ref.utf8)
            && lhs.branch.id == rhs.branch.id && lhs.upstream.id == rhs.upstream.id
            && lhs.upstreamCommit == rhs.upstreamCommit && lhs.upstreamName == rhs.upstreamName
            && lhs.ahead == rhs.ahead && lhs.behind == rhs.behind
    }

    func matchesWorktree(_ path: String) -> Bool {
        WorktreePaths.resolved(path).utf8.elementsEqual(root.path.utf8)
    }

    public func mismatch(in snapshot: RepoSnapshot) -> PullReviewError? {
        guard matchesWorktree(snapshot.root.path) else { return .unreadable }
        let name = snapshot.status.branch
        guard let name, name.utf8.elementsEqual(branchName.utf8) else {
            return .branchChanged(reviewed: branchName, current: name)
        }
        guard let head = snapshot.refs.localBranches.first(where: \.isHead),
            head.name.utf8.elementsEqual(name.utf8), head.sha == snapshot.status.headSha else { return .unreadable }
        guard head.fullUpstreamRef?.utf8.elementsEqual(upstream.ref.utf8) == true else { return .upstreamChanged }
        guard let observed = snapshot.refs.checkedOutTracking, let path = observed.worktreePath,
            matchesWorktree(path) else { return .unreadable }
        guard head.sha == branch.id, observed.upstreamObject == upstream.id else { return .tipsChanged }
        guard let commit = observed.upstreamCommit else { return .unreadable }
        return commit == upstreamCommit ? nil : .tipsChanged
    }
}

public enum PullReviewError: Error, Sendable, Equatable {
    case branchChanged(reviewed: String, current: String?)
    case upstreamChanged
    case tipsChanged
    case unreadable
}
