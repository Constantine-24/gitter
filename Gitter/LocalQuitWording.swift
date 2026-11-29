enum LocalQuitWording {
    static let waitingTitle = "Finishing Git operations"
    static let cleanTitle = "Git operations finished"
    static let attentionTitle = "Git operations need attention"
    static let waitingDetail = "Gitter will show you the results before quitting."
    static let cleanDetail = "Review the results before quitting Gitter."
    static let attentionDetail = "Quit was canceled. Open the affected repository to review the result."
    static let cancel = "Cancel Quit"
    static let keepOpen = "Keep Open"
    static let quit = "Quit Gitter"
    static let show = "Show Repository"
    static let operation = "Git operation"
    static let pull = "Pull"
    static let repository = "Repository"
    static let unverified = "Gitter could not verify the result. Review the repository before quitting."
    static let confirmation = "Review the confirmation in this repository."
    static func running(_ action: String) -> String { "\(action) in progress" }
    static func completed(_ action: String) -> String { "\(action) finished" }
    static func commit(_ sha: String) -> String { "Created commit \(sha.prefix(8))" }
    static func timedOut(_ action: String) -> String { "\(action) was still running when Gitter canceled Quit." }

    static func housekeepingAction(_ kind: RemoteActivity.Kind) -> String? {
        switch kind {
        case .prune: "Prune"
        case .fastForward: "Fast-forward"
        case .renameRemote: "Rename remote"
        case .removeRemote: "Remove remote"
        default: nil
        }
    }
}
