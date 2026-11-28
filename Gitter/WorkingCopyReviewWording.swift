import GitCore

enum WorkingCopyReviewWording {
    static let reviewChanges = "Review Changes"
    static let changedFiles = "Changed Files"
    static let done = "Done"
    static let retry = "Retry"
    static let empty = "No Local Changes"
    static let choose = "Select a Changed File"
    static let loading = "Reading changes…"
    static let binary = "Binary file"
    static let patchTooLarge = "This change is too large to preview."
    static let noText = "No text changes"

    static func summary(_ file: FileStatus, staged: Bool) -> String {
        let layer = staged ? "Staged" : "Unstaged"
        let kind: String = switch staged ? file.staged : file.unstaged {
        case .modified: "Modified"
        case .added: "Added"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .copied: "Copied"
        case .typeChanged: "Type changed"
        case .unmerged: "Conflicted"
        case .untracked: "Untracked"
        case .ignored: "Ignored"
        case .unknown, nil: "Changed"
        }
        return "\(layer) · \(kind)"
    }

    static func source(_ file: FileStatus, staged: Bool) -> String? {
        guard let original = file.originalPath else { return nil }
        switch staged ? file.staged : file.unstaged {
        case .renamed: return "Renamed from \(WorktreeWording.displayPath(original))"
        case .copied: return "Copied from \(WorktreeWording.displayPath(original))"
        default: return nil
        }
    }

    static func special(_ file: FileStatus, staged: Bool) -> String? {
        if file.conflict != nil || file.staged == .unmerged || file.unstaged == .unmerged { return "Unresolved conflict" }
        if file.isNestedRepository { return "Nested Git repository" }
        if file.involvesSubmodule(staged: staged) { return "Submodule" }
        return nil
    }
}
