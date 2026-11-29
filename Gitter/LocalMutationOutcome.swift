struct LocalMutationID: Hashable {
    let generation: Int
    let sequence: Int
}

struct LocalMutationOutcome: Equatable {
    enum Disposition: Equatable {
        case completed
        case needsAttention
    }

    let id: LocalMutationID
    let actionName: String?
    let disposition: Disposition
    let resultText: String?
    let recoveryNotice: Notice?
    let confirmation: BranchSheet?
}

enum LocalMutationWording {
    static let stage = "Stage"
    static let unstage = "Unstage"
    static let unstageAll = "Unstage All"
    static let commit = "Commit"
    static let amendCommit = "Amend Commit"
    static let unresolvedConflicts = "The repository has unresolved conflicts."
    static let quitPending = "Finish the Quit request before starting another Git operation."

    static func refreshFailed(_ detail: String) -> String {
        "Gitter could not verify the repository's state after the operation. \(detail)"
    }
}
