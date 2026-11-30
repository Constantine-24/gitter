import Foundation

/// Device and inode distinguish a replacement checkout at the very same path, including
/// a replaced per-worktree Git administrative directory in a surviving worktree folder.
struct PullCheckout: Sendable, Hashable {
    struct Directory: Sendable, Hashable {
        let device: dev_t
        let inode: ino_t
    }
    let worktree: Directory
    let administrativeDirectory: Directory
}

/// A diverged Pull's immutable operands and the counts shown for them.
public struct PullReview: Sendable, Hashable {
    public let root: URL
    let checkout: PullCheckout
    let replacements: Data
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
        lhs.root == rhs.root && lhs.checkout == rhs.checkout && lhs.replacements == rhs.replacements
            && lhs.branch.ref.utf8.elementsEqual(rhs.branch.ref.utf8)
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
        guard let observed = snapshot.refs.checkedOutTracking, let checkout = observed.checkout else { return .unreadable }
        guard self.checkout == checkout else { return .checkoutChanged }
        guard head.sha == branch.id, observed.upstreamObject == upstream.id else { return .tipsChanged }
        guard let commit = observed.upstreamCommit else { return .unreadable }
        guard commit == upstreamCommit else { return .tipsChanged }
        guard let replacements = observed.replacements else { return .unreadable }
        guard self.replacements == replacements, head.tracking == .counts(ahead: ahead, behind: behind)
        else { return .historyChanged }
        return nil
    }
}

public enum PullReviewError: Error, Sendable, Equatable {
    case branchChanged(reviewed: String, current: String?)
    case upstreamChanged
    case checkoutChanged
    case historyChanged
    case tipsChanged
    case unreadable
}
