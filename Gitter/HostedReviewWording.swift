import GitCore

// Provider text is passed to Text(verbatim:). These strings describe Gitter's own state and actions.
enum HostedReviewWording {
    static let title = "Hosted Review"
    static let diffPane = "Diff"
    static let reviewPane = "Review"
    static let finishSummaryBeforeDiff = "Finish or discard the unsaved Review Summary before switching to Diff."
    static let connections = "Review Connections"
    static let openSettings = "Open Settings"
    static let provider = "Provider"
    static let gitLabAddress = "GitLab HTTPS address"
    static let token = "Personal access token"
    static let connect = "Connect"
    static let disconnect = "Remove Connection"
    static let disconnectPrompt = "Remove this review connection?"
    static let disconnectExplanation = "Gitter will remove the saved token from Keychain. Drafts stay saved for this account."
    static let connectionBusy = "Wait for the review write to finish before changing connections."
    static let noSavedConnections = "No review connections"
    static let githubTokenHelp = "Use a GitHub token with access to the repository and read and write permission for pull requests."
    static let gitlabTokenHelp = "Use a GitLab personal access token with the api scope. The account must have access to the project."
    static let project = "Project"
    static let chooseProject = "Choose a project"
    static let account = "Account"
    static let chooseAccount = "Choose an account"
    static let request = "Request"
    static let requests = "Open Requests"
    static let noOpenRequests = "No open requests"
    static let chooseRequest = "Choose a request"
    static let change = "Change"
    static let openRequestLink = "Open Link…"
    static let requestLinkTitle = "Open Request Link"
    static let requestLink = "Request link"
    static let open = "Open"
    static let openInBrowser = "Open in Browser"
    static let refresh = "Refresh Hosted Review"
    static let done = "Done"
    static let cancel = "Cancel"
    static let loading = "Loading Hosted Review"
    static let saving = "Saving Review Changes"
    static let files = "Changed Files"
    static let noFiles = "No changed files available"
    static let chooseFile = "Choose a changed file"
    static let patchUnavailable = "This patch is unavailable in Gitter. Open the request in your browser to see the change."
    static let incompleteFiles = "The provider returned only part of the file list. Open the request in your browser to check for more changes."
    static let discussions = "Request Discussions"
    static let outsideDiffFeedback = "Outside Current Diff"
    static let olderRevision = "Older Revision"
    static let noDiscussions = "None yet"
    static let reply = "Reply"
    static let replyTitle = "Reply to Discussion"
    static let replyEditor = "Discussion Reply"
    static let replyPrompt = "Write a reply…"
    static let postReply = "Post Reply"
    static let postingReply = "Posting Reply"
    static let replyNotPosted = "The reply could not be posted. Your text is still here."
    static let replyStorage = "Gitter could not update local reply storage. Your text is still here."
    static let discardReplyPrompt = "Discard the unsent reply?"
    static let keepEditingReply = "Keep Editing"
    static let discardReply = "Discard Reply"
    static let resolveDiscussion = "Resolve"
    static let reopenDiscussion = "Reopen"
    static let resolvedDiscussion = "Resolved"
    static let replyRecoveries = "Reply Copies for Recovery"
    static let replyRecoveryExplanation = "Check the discussion in your browser before reusing a copy."
    static let copyReply = "Copy Reply"
    static let discardReplyCopy = "Discard Copy…"
    static let discardReplyCopyPrompt = "Discard this local reply copy?"
    static let confirmDiscardReplyCopy = "Discard Copy"
    static let draft = "Draft"
    static let closed = "Closed"
    static let revision = "Revision"
    static let base = "Base"
    static let head = "Head"
    static let start = "Start"
    static let entireRequest = "Entire request"
    static let drafts = "Drafts"
    static let nonePending = "No saved drafts"
    static let addComment = "Add Draft Comment"
    static let saveDraft = "Save Draft"
    static let editDraft = "Edit Draft"
    static let deleteDraft = "Delete Draft"
    static let deletePrompt = "Delete this draft comment?"
    static let reanchor = "Move to Current Diff…"
    static let staleDraft = "This comment refers to an older or unavailable revision. Choose a line in the current diff before posting."
    static let staleDraftsBlockPosting = "Before posting, open \(outsideDiffFeedback) and choose \(reanchor) for drafts that need a new line."
    static let reanchorInstruction = "Choose a comment button on the line where this draft should move."
    static let summary = "Review Summary"
    static let summaryPrompt = "Write a review summary…"
    static let draftPrompt = "Write a comment…"
    static let feedbackFormat = "Feedback Format"
    static let richText = "Rich Text"
    static let markdown = "Markdown"
    static let inlineCode = "Inline Code"
    static let codeBlock = "Code Block"
    static let bold = "Bold"
    static let italic = "Italic"
    static let codeLanguage = "Code language (optional)"
    static let markdownOnly = "This draft uses formatting that can be edited in Markdown."
    static let invalidFeedbackFormat = "This formatting cannot be saved as Markdown. Adjust the formatting or undo the last edit."
    static let finishInMarkdown = "Switch to Markdown to keep this text and continue editing."
    static let feedbackSaveRefused = "The summary could not be saved. Your changes are still here."
    static let feedbackSourceChanged = "The saved summary changed. Copy any edits you want to keep before discarding this edit."
    static let retryFeedbackSave = "Retry Saving Summary"
    static let discardFeedback = "Discard Unsaved Edit…"
    static let discardFeedbackPrompt = "Discard the unsaved edit?"
    static let discardFeedbackConfirm = "Discard Edit"
    static let unsettledSummary = "Finish or discard the unsaved Review Summary before leaving this review."
    static let summaryContextExpired = "This review account or project is no longer available. Copy any edits you want to keep, then discard the unsaved edit."
    static let quitWhileEditingSummary = "Finish or discard the unsaved Review Summary before quitting Gitter."
    static let verdict = "Verdict"
    static let reviewAndPost = "Review and Post…"
    static let confirm = "Confirm Hosted Review"
    static let post = "Post Review"
    static let retryApproval = "Retry Approval…"
    static let approvalOnly = "Approve Revision"
    static let limitedVerdicts = "The provider limits the actions available for this request. Open it in your browser for the provider’s review controls."
    static let inspectOutcome = "Refresh the request and inspect its drafts and discussions. Check the request in your browser before deciding whether to try again."
    static let acknowledgeOutcome = "I Checked the Outcome"
    static let recoveryDrafts = "Draft Copies for Recovery"
    static let recoveryDraftExplanation = "Gitter kept copies of the draft text from the unconfirmed review. Check GitLab before reusing any of it."
    static let useRecoveryCopy = "Recreate Draft…"
    static let moveRecoveryCopy = "Choose a Line…"
    static let summaryUnsupported = "This GitLab server can post saved drafts from Gitter. Use your browser to post a review summary."
    static let discardRecoveryDrafts = "Discard Recovery Copies"
    static let discardRecoveryPrompt = "Discard these local draft copies?"
    static let feedbackPublished = "Review feedback posted."
    static let someFeedbackPublished = "Some review feedback posted."
    static let verdictApplied = "Review verdict recorded."
    static let verdictWithPartialFeedback = "Review verdict recorded. Some feedback posted."
    static let feedbackOnly = "Feedback posted. Approval still needs attention."
    static let reviewUnconfirmed = "The provider could not confirm the review result."
    static let writeUnconfirmed = "Write outcome unconfirmed."
    static let reviewNeedsAttention = "Review needs attention."
    static let reviewRecovery = "Review Recovery"
    static let recoveryHeading = "Recovery"
    static let noProject = "No GitHub or connected GitLab project matches this repository’s remotes. For a self-managed GitLab instance, add its HTTPS address in Settings."
    static let noConnection = "Connect an account for this project in Settings."
    static let chooseAnotherProject = "The selected project is no longer available. Choose another project in the sidebar."
    static let chooseAnotherAccount = "The selected account is no longer available. Choose another account in the sidebar."
    static let invalidRequestURL = "Paste a pull or merge request URL for the selected project."
    static let draftStorage = "Gitter could not access the saved drafts for this request."
    static let reviewBusy = "A review write is in progress. Wait for it to finish."
    static let invalidDraft = "The draft could not be saved for this revision. Check the comment text and choose a line in the current diff."
    static let browserDraft = "This draft must be managed in GitLab. Open the merge request in your browser to continue."
    static let browserDraftsBlockPosting = "Some drafts must be managed in GitLab before posting this review."
    static let draftEditorOpen = "Save or cancel the open hosted review draft before continuing."
    static let replyEditorOpen = "Post or cancel the open discussion reply before continuing."
    static let quitWhileEditingReply = "Post or cancel the discussion reply before quitting Gitter."
    static let quitWhileEditingDraft = "Save or cancel the hosted review draft before quitting Gitter."
    static let gitLabUnsupported = "This GitLab action is unavailable in Gitter. For older GitLab versions, clear the summary to publish supported saved drafts. Use the browser for drafts with GitLab quick actions."

    static func providerName(_ provider: HostedProvider) -> String {
        switch provider {
        case .gitHub: "GitHub"
        case .gitLab: "GitLab"
        }
    }

    static func verdictName(_ verdict: HostedVerdict) -> String {
        switch verdict {
        case .comment: "Comment"
        case .approve: "Approve"
        case .requestChanges: "Request changes"
        }
    }

    static func requestNumber(_ number: Int, provider: HostedProvider) -> String {
        "\(provider == .gitHub ? "#" : "!")\(number)"
    }

    static func requestLabel(_ request: HostedRequest, provider: HostedProvider) -> String {
        "\(requestNumber(request.number, provider: provider))  \(request.title)"
    }

    static func requestAttribution(_ request: HostedRequest, provider: HostedProvider) -> String {
        "\(requestNumber(request.number, provider: provider)) · \(request.author)"
    }

    static func changeContext(_ name: String) -> String {
        "Change \(name.lowercased())"
    }

    static func accountContext(_ connection: HostedConnection) -> String {
        "\(connection.identity.username) · \(providerName(connection.provider))"
    }

    static func accountLabel(_ connection: HostedConnection) -> String {
        "\(accountContext(connection)) · \(connection.baseURL.absoluteString)"
    }

    static func projectLabel(_ project: HostedProject) -> String {
        "\(project.path) · \(project.baseURL.absoluteString)"
    }

    static func discussionTarget(_ target: HostedThreadTarget) -> String {
        "Discussion \(target.displayID)"
    }

    static func resolutionAttempt(_ attempt: HostedResolutionAttempt) -> String {
        let action = attempt.desired ? "Resolve attempted" : "Reopen attempted"
        return "\(discussionTarget(attempt.target)) · \(action)"
    }

    static func threadOutcome(_ outcome: HostedReviewSession.ThreadOutcome) -> String {
        switch outcome {
        case .replyPosted: "Reply posted."
        case .resolved: "Discussion resolved."
        case .reopened: "Discussion reopened."
        }
    }

    static func submissionStatus(_ outcome: HostedSubmission) -> String? {
        if outcome.requiresReconciliation {
            if outcome.feedbackPublished { return outcome.verdictApplied ? verdictWithPartialFeedback : someFeedbackPublished }
            return outcome.verdictApplied ? verdictApplied : nil
        }
        if outcome.message != nil { return reviewNeedsAttention }
        if outcome.feedbackPublished { return outcome.verdictApplied ? feedbackPublished : feedbackOnly }
        return outcome.verdictApplied ? verdictApplied : reviewUnconfirmed
    }

    static func requestLinkHint(_ project: HostedProject) -> String {
        let kind = project.provider == .gitHub ? "pull request" : "merge request"
        return "Paste a \(kind) link for \(project.path) on \(project.baseURL.absoluteString)."
    }

    static func changeLabel(_ kind: FileDiffKind) -> String {
        switch kind {
        case .added: "Added"
        case .copied: "Copied"
        case .deleted: "Deleted"
        case .modified: "Modified"
        case .renamed: "Renamed"
        }
    }

    static func lineLabel(_ number: Int, old: Bool) -> String {
        old ? "Comment on old line \(number)" : "Comment on new line \(number)"
    }

    static func inlineFeedbackDetails(threads: Int, drafts: Int) -> String {
        let discussionCount = "\(threads) \(threads == 1 ? "discussion" : "discussions")"
        let draftCount = "\(drafts) \(drafts == 1 ? "draft" : "drafts")"
        if threads == 0 { return draftCount }
        if drafts == 0 { return discussionCount }
        return "\(discussionCount), \(draftCount)"
    }

    static func fileFeedbackDetails(_ cues: HostedReviewInlineFeedback.Cues) -> String {
        let unresolved = "\(cues.unresolved) unresolved \(cues.unresolved == 1 ? "discussion" : "discussions")"
        let unknown = "\(cues.unknown) \(cues.unknown == 1 ? "discussion" : "discussions") with unknown status"
        let drafts = "\(cues.drafts) \(cues.drafts == 1 ? "draft" : "drafts")"
        return [
            cues.unresolved > 0 ? unresolved : nil,
            cues.unknown > 0 ? unknown : nil,
            cues.drafts > 0 ? drafts : nil
        ].compactMap { $0 }.joined(separator: ", ")
    }

    static func inlineFeedbackLabel(isExpanded: Bool, oldLine: Int?, newLine: Int?) -> String {
        let title = isExpanded ? "Hide Inline Feedback" : "Show Inline Feedback"
        guard let line = lineLocation(old: oldLine, new: newLine) else { return title }
        return "\(title), \(line)"
    }

    static func location(_ anchor: HostedLineAnchor?) -> String {
        guard let anchor else { return entireRequest }
        let path = WorktreeWording.displayPath(anchor.newPath ?? anchor.oldPath ?? "")
        guard let line = lineLocation(old: anchor.oldLine, new: anchor.newLine) else { return path }
        return "\(path) · \(line)"
    }

    private static func lineLocation(old: Int?, new: Int?) -> String? {
        switch (old, new) {
        case let (old?, new?): return "Old line \(old), new line \(new)"
        case let (old?, nil): return "Old line \(old)"
        case let (nil, new?): return "New line \(new)"
        case (nil, nil): return nil
        }
    }

    static func draftScope(provider: HostedProvider, count: Int, approvalOnly: Bool, postsFeedback: Bool) -> String {
        if approvalOnly {
            return "Retry approval for this revision. Previously published feedback will stay as posted."
        }
        switch provider {
        case .gitHub:
            return "Post \(count) inline \(count == 1 ? "comment" : "comments") from Gitter."
        case .gitLab:
            guard postsFeedback else { return "Approve this revision only. GitLab will keep pending drafts for a future review." }
            return "GitLab will publish every draft pending for this account on this merge request when it processes the review. That includes drafts added after Gitter’s final check. Gitter found \(count) pending \(count == 1 ? "draft" : "drafts")."
        }
    }

    static func issue(_ issue: HostedReviewSession.Issue, provider: HostedProvider?) -> String {
        switch issue {
        case .noProject: noProject
        case .noConnection: noConnection
        case .chooseAnotherProject: chooseAnotherProject
        case .chooseAnotherAccount: chooseAnotherAccount
        case let .review(problem): problem == .unsupported && provider == .gitLab ? gitLabUnsupported : error(problem)
        case let .http(status): error(HostedHTTPError(status: status))
        case .draftStorage: draftStorage
        case .busy: reviewBusy
        case .invalidDraft: invalidDraft
        case .draftEditorOpen: draftEditorOpen
        case .replyEditorOpen: replyEditorOpen
        case .unsettledSummary: unsettledSummary
        case .reconcile: inspectOutcome
        }
    }

    static func replyIssue(_ issue: HostedReviewSession.Issue?, provider: HostedProvider) -> String {
        guard let issue else { return replyNotPosted }
        switch issue {
        case .draftStorage:
            return replyStorage
        case .review(.threadChanged), .review(.revisionChanged):
            return "Copy your reply text, close this sheet, and refresh the review before trying again."
        case .reconcile:
            return "Copy your reply text, close this sheet, and refresh the review. Check the discussion in your browser and choose \(acknowledgeOutcome) before starting a new reply."
        default:
            return self.issue(issue, provider: provider)
        }
    }

    static func offersSettings(for issue: HostedReviewSession.Issue) -> Bool {
        switch issue {
        case .review(.credentials), .http(401): true
        default: false
        }
    }

    static func error(_ error: Error) -> String {
        if let error = error as? HostedReviewError {
            switch error {
            case .unsupported: return "This action or draft is unavailable in Gitter. Open the request in your browser to continue."
            case .invalidEndpoint: return "Enter a supported HTTPS provider address."
            case .invalidResponse: return "The provider returned an unreadable response."
            case .responseTooLarge: return "The provider response is too large. Open the request in your browser."
            case .transport: return "Gitter could not reach the provider. Try refreshing the review."
            case .credentials: return "Gitter could not use this account’s token. Check the token in Settings."
            case .revisionChanged: return "The request revision changed. Refresh and review your drafts against the current diff."
            case .draftsChanged: return "The saved drafts changed. Refresh and check the full draft list before posting."
            case .threadChanged: return "This discussion changed. Refresh the review and check the discussion before trying again."
            case .unavailable: return "The request or action is unavailable. Check the request in your browser."
            case .permissionDenied: return "This account lacks permission for the requested action."
            case .ambiguous: return inspectOutcome
            }
        }
        if let error = error as? HostedHTTPError {
            switch error.status {
            case 401: return self.error(HostedReviewError.credentials)
            case 403: return self.error(HostedReviewError.permissionDenied)
            case 404: return self.error(HostedReviewError.unavailable)
            case 422: return "The provider refused the review. Check for changed lines, a browser review in progress, or invalid review text."
            default: break
            }
        }
        return "The provider request could not be completed."
    }
}
