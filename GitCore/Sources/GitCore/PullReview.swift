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

    public func mismatch(in snapshot: RepoSnapshot) -> PullReviewError? {
        guard snapshot.root == root else { return .unreadable }
        let name = snapshot.status.branch
        guard name == branchName else { return .branchChanged(reviewed: branchName, current: name) }
        guard let head = snapshot.refs.localBranches.first(where: \.isHead),
            head.name == name, head.sha == snapshot.status.headSha else { return .unreadable }
        guard head.fullUpstreamRef == upstream.ref else { return .upstreamChanged }
        guard head.sha == branch.id, snapshot.refs.walkedRefs[upstream.ref] == upstream.id else { return .tipsChanged }
        return nil
    }
}

public enum PullReviewError: Error, Sendable, Equatable {
    case branchChanged(reviewed: String, current: String?)
    case upstreamChanged
    case tipsChanged
    case unreadable
}
