import Foundation
import GitCore

enum HostedProvider: String, Codable, Hashable, Sendable {
    case gitHub, gitLab
}

struct HostedProject: Codable, Hashable, Sendable {
    let provider: HostedProvider
    let baseURL: URL
    let path: String
}

struct HostedIdentity: Codable, Hashable, Sendable {
    let id: String
    let username: String
}

struct HostedConnection: Codable, Hashable, Sendable {
    let provider: HostedProvider
    let baseURL: URL
    let identity: HostedIdentity
}

struct HostedRequest: Hashable, Identifiable, Sendable {
    let number: Int
    let title: String
    let author: String
    let sourceBranch: String
    let targetBranch: String
    let isDraft: Bool
    let isOpen: Bool
    let webURL: URL

    var id: Int { number }
}

struct HostedRevision: Codable, Hashable, Sendable {
    let base: String
    let head: String
    let start: String?
}

struct HostedFile: Hashable, Identifiable, Sendable {
    let oldPath: String?
    let newPath: String?
    let kind: FileDiffKind
    let omission: String?
    let parsedDiff: FileDiff?

    init(oldPath: String?, newPath: String?, kind: FileDiffKind, patch: String?, omission: String? = nil) {
        self.oldPath = oldPath
        self.newPath = newPath
        self.kind = kind
        self.omission = omission
        if omission == nil, let patch, let hunks = HostedPatch.hunks(in: patch) {
            parsedDiff = FileDiff(oldPath: oldPath, newPath: newPath, kind: kind, isBinary: false, hunks: hunks)
        } else {
            parsedDiff = nil
        }
    }

    var displayPath: String { newPath ?? oldPath ?? "" }
    var id: String { displayPath }
}

struct HostedLineAnchor: Codable, Hashable, Sendable {
    let oldPath: String?
    let newPath: String?
    let oldLine: Int?
    let newLine: Int?
}

struct HostedDraft: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let body: String
    let anchor: HostedLineAnchor?
    let revision: HostedRevision?
    let requiresBrowser: Bool?

    init(id: String, body: String, anchor: HostedLineAnchor?, revision: HostedRevision?, requiresBrowser: Bool? = nil) {
        self.id = id
        self.body = body
        self.anchor = anchor
        self.revision = revision
        self.requiresBrowser = requiresBrowser
    }
}

struct HostedDiscussion: Hashable, Identifiable, Sendable {
    let id: String
    let author: String
    let body: String
    let anchor: HostedLineAnchor?
    let revision: HostedRevision?
    let isOutdated: Bool
    let threadID: String
    /// Diff feedback can belong to a file or a line the current patch cannot show.
    let hasDiffLocation: Bool

    init(id: String, author: String, body: String, anchor: HostedLineAnchor?, revision: HostedRevision?,
         isOutdated: Bool, threadID: String? = nil, hasDiffLocation: Bool? = nil) {
        self.id = id
        self.author = author
        self.body = body
        self.anchor = anchor
        self.revision = revision
        self.isOutdated = isOutdated
        self.threadID = threadID ?? id
        self.hasDiffLocation = hasDiffLocation ?? (anchor != nil)
    }
}

enum HostedVerdict: String, Hashable, Sendable {
    case comment, approve, requestChanges
}

struct HostedThreadTarget: Codable, Hashable, Sendable {
    enum ID: Codable, Hashable, Sendable {
        case gitHub(rootCommentID: Int)
        case gitLab(discussionID: String, rootNoteID: Int)
    }

    let project: HostedProject
    let number: Int
    let id: ID

    var displayID: String {
        switch id {
        case let .gitHub(rootCommentID): String(rootCommentID)
        case let .gitLab(discussionID, _): discussionID
        }
    }
}

enum HostedThreadOperation: Equatable, Sendable {
    case reply(String)
    case setResolved(Bool)
}

struct HostedThreadActions: Hashable, Sendable {
    struct Resolution: Hashable, Sendable {
        let gitHubThreadID: String?
        let isResolved: Bool
        let canResolve: Bool
        let canReopen: Bool
        let gitLabResolvableNoteIDs: Set<Int>?

        init(gitHubThreadID: String?, isResolved: Bool, canResolve: Bool, canReopen: Bool,
             gitLabResolvableNoteIDs: Set<Int>? = nil) {
            self.gitHubThreadID = gitHubThreadID
            self.isResolved = isResolved
            self.canResolve = canResolve
            self.canReopen = canReopen
            self.gitLabResolvableNoteIDs = gitLabResolvableNoteIDs
        }
    }

    let target: HostedThreadTarget
    let resolution: Resolution?

    func canSetResolved(_ desired: Bool) -> Bool {
        guard let resolution, resolution.isResolved != desired else { return false }
        return desired ? resolution.canResolve : resolution.canReopen
    }
}

struct HostedReviewSnapshot: Sendable {
    let request: HostedRequest
    let revision: HostedRevision
    let files: [HostedFile]
    let discussions: [HostedDiscussion]
    let verdicts: Set<HostedVerdict>
    let filesIncomplete: Bool
    let supportsSummary: Bool
    let threadActions: [String: HostedThreadActions]

    init(request: HostedRequest, revision: HostedRevision, files: [HostedFile], discussions: [HostedDiscussion],
         verdicts: Set<HostedVerdict>, filesIncomplete: Bool, supportsSummary: Bool = true,
         threadActions: [String: HostedThreadActions] = [:]) {
        self.request = request
        self.revision = revision
        self.files = files
        self.discussions = discussions
        self.verdicts = verdicts
        self.filesIncomplete = filesIncomplete
        self.supportsSummary = supportsSummary
        self.threadActions = threadActions
    }
}

enum HostedReviewError: Error, Equatable, Sendable {
    case unsupported
    case invalidEndpoint
    case invalidResponse
    case responseTooLarge
    case transport
    case credentials
    case revisionChanged
    case draftsChanged
    case threadChanged
    case unavailable
    case permissionDenied
    case ambiguous
}

struct HostedSubmission: Sendable {
    let feedbackPublished: Bool
    let verdictApplied: Bool
    let message: String?
    let canRetryApproval: Bool
    let requiresReconciliation: Bool

    init(feedbackPublished: Bool, verdictApplied: Bool, message: String? = nil,
         canRetryApproval: Bool = false, requiresReconciliation: Bool = false) {
        self.feedbackPublished = feedbackPublished
        self.verdictApplied = verdictApplied
        self.message = message
        self.canRetryApproval = canRetryApproval
        self.requiresReconciliation = requiresReconciliation
    }
}

protocol HostedReviewClient: Sendable {
    func identity() async throws -> HostedIdentity
    func openRequests(in project: HostedProject) async throws -> [HostedRequest]
    func snapshot(in project: HostedProject, number: Int) async throws -> HostedReviewSnapshot
    func mutateThread(_ operation: HostedThreadOperation, on actions: HostedThreadActions, accountID: String) async throws
    func pendingDrafts(in project: HostedProject, number: Int) async throws -> [HostedDraft]
    func saveDraft(in project: HostedProject, number: Int, draft: HostedDraft,
                   replacing original: HostedDraft?) async throws -> HostedDraft
    func deleteDraft(in project: HostedProject, number: Int, draft: HostedDraft) async throws
    func submit(in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft],
                summary: String, verdict: HostedVerdict) async throws -> HostedSubmission
}

extension HostedReviewClient {
    func mutateThread(_ operation: HostedThreadOperation, on actions: HostedThreadActions, accountID: String) async throws {
        throw HostedReviewError.unsupported
    }

    func pendingDrafts(in project: HostedProject, number: Int) async throws -> [HostedDraft] { [] }

    func saveDraft(in project: HostedProject, number: Int, draft: HostedDraft,
                   replacing original: HostedDraft?) async throws -> HostedDraft {
        throw HostedReviewError.unsupported
    }

    func deleteDraft(in project: HostedProject, number: Int, draft: HostedDraft) async throws {
        throw HostedReviewError.unsupported
    }
}
