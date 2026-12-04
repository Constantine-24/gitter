import SwiftUI

struct HostedReviewFeedbackView: View {
    @Bindable var session: HostedReviewSession
    let snapshot: HostedReviewSnapshot
    let feedback: HostedReviewInlineFeedback
    let draftActions: HostedReviewDraftActions
    var isPaneVisible = true
    var recoveryNavigation: UUID?
    @FocusState private var recoveryFocused: Bool
    @AccessibilityFocusState private var recoveryAccessibilityFocused: Bool
    private enum ScrollTarget { case recovery }

    private var browserURL: URL? { draftActions.browserURL }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if HostedReviewRecoveryView.isAvailable(for: session) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(HostedReviewWording.recoveryHeading)
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                                .focusable()
                                .focused($recoveryFocused)
                                .accessibilityFocused($recoveryAccessibilityFocused)
                            HostedReviewRecoveryView(session: session, draftActions: draftActions)
                        }
                        .id(ScrollTarget.recovery)
                    }
                    review
                    Divider()
                    drafts
                    Divider()
                    discussions
                    if !feedback.unavailableThreads.isEmpty || !feedback.unavailableDrafts.isEmpty {
                        Divider()
                        unavailableFeedback
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: recoveryNavigation) {
                guard recoveryNavigation != nil, isPaneVisible, !session.hasUnsettledSummary else { return }
                proxy.scrollTo(ScrollTarget.recovery, anchor: .top)
                recoveryFocused = true
                recoveryAccessibilityFocused = true
            }
        }
    }

    private var drafts: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(HostedReviewWording.drafts).font(.headline)
                if !session.drafts.isEmpty {
                    Text(session.drafts.count, format: .number)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if session.project?.provider == .gitLab {
                    Spacer(minLength: 0)
                    Button(HostedReviewWording.addComment) { draftActions.edit(nil) }
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(!session.canEdit)
                }
            }
            if session.drafts.isEmpty {
                Text(HostedReviewWording.nonePending).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(feedback.requestDrafts) { draft in
                HostedSavedDraftCard(draft: draft, actions: draftActions)
            }
        }
    }

    private var review: some View {
        let limitsVerdicts = snapshot.verdicts.count < 3 && snapshot.request.isOpen
        let moreReviewURL = limitsVerdicts ? browserURL : nil
        let hasBrowserDrafts = session.drafts.contains { $0.requiresBrowser == true }
        let hasMovableStaleDrafts = snapshot.request.isOpen && feedback.unavailableDrafts.contains {
            $0.requiresBrowser != true && !session.canKeepDraftAnchor($0)
        }
        return VStack(alignment: .leading, spacing: 6) {
            if let scope = summaryScope, snapshot.supportsSummary || !session.summary.isEmpty || session.hasUnsettledSummary {
                Text(HostedReviewWording.summary).font(.headline)
                HostedFeedbackEditor(source: summaryBinding(for: scope), blocksSubmission: summaryPending(for: scope),
                    title: HostedReviewWording.summary, prompt: HostedReviewWording.summaryPrompt,
                    height: 90, canEdit: session.canEdit, isPaneVisible: isPaneVisible)
                    .id(scope)
                if session.summaryContextExpired {
                    Text(HostedReviewWording.summaryContextExpired).font(.callout).foregroundStyle(.red)
                }
            }
            if !snapshot.supportsSummary {
                Text(HostedReviewWording.summaryUnsupported).font(.callout).foregroundStyle(.secondary)
                if !hasBrowserDrafts, moreReviewURL == nil, let browserURL {
                    Link(HostedReviewWording.openInBrowser, destination: browserURL)
                }
            }
            submissionControls
            if hasMovableStaleDrafts {
                Text(HostedReviewWording.staleDraftsBlockPosting).font(.caption).foregroundStyle(.secondary)
            }
            if hasBrowserDrafts {
                Text(HostedReviewWording.browserDraftsBlockPosting).font(.caption).foregroundStyle(.secondary)
                if let browserURL { Link(HostedReviewWording.openInBrowser, destination: browserURL).font(.caption) }
            } else if limitsVerdicts {
                if let moreReviewURL {
                    Link(HostedReviewWording.openInBrowser, destination: moreReviewURL).font(.caption)
                } else {
                    Text(HostedReviewWording.limitedVerdicts).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var submissionControls: some View {
        ViewThatFits(in: .horizontal) {
            submissionRow(showsVerdictLabel: true)
            submissionRow(showsVerdictLabel: false)
            VStack(alignment: .leading, spacing: 6) {
                verdictPicker(showsLabel: true)
                reviewAndPost.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .controlSize(.small)
    }

    private func submissionRow(showsVerdictLabel: Bool) -> some View {
        HStack(spacing: 0) {
            verdictPicker(showsLabel: showsVerdictLabel)
            Spacer(minLength: 8)
            reviewAndPost
        }
    }

    @ViewBuilder private func verdictPicker(showsLabel: Bool) -> some View {
        if !snapshot.verdicts.isEmpty {
            let picker = Picker(HostedReviewWording.verdict, selection: $session.verdict) {
                ForEach([HostedVerdict.comment, .approve, .requestChanges].filter(snapshot.verdicts.contains), id: \.self) { verdict in
                    Text(HostedReviewWording.verdictName(verdict)).tag(verdict)
                }
            }
            .accessibilityLabel(HostedReviewWording.verdict)
            .fixedSize()
            .disabled(!session.canEdit)
            if showsLabel { picker } else { picker.labelsHidden() }
        }
    }

    private var reviewAndPost: some View {
        Button(HostedReviewWording.reviewAndPost) { session.prepareSubmission() }
            .buttonStyle(.borderedProminent)
            .fixedSize()
            .disabled(!session.canPrepareSubmission)
    }

    private var summaryScope: HostedDraftScope? {
        guard let project = session.project, let account = session.connection, let number = session.number else { return nil }
        return HostedDraftScope(project: project, accountID: account.identity.id, number: number)
    }

    private func summaryBinding(for scope: HostedDraftScope) -> Binding<String> {
        Binding(get: { summaryScope == scope ? session.summary : "" }, set: {
            guard summaryScope == scope else { return }
            session.summary = $0
        })
    }

    private func summaryPending(for scope: HostedDraftScope) -> Binding<Bool> {
        Binding(get: { summaryScope == scope && session.hasUnsettledSummary },
                set: { session.setSummaryUnsettled($0, for: scope) })
    }

    @ViewBuilder private var discussions: some View {
        if feedback.requestThreads.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(HostedReviewWording.discussions).font(.headline)
                Text(HostedReviewWording.noDiscussions).font(.caption).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(HostedReviewWording.discussions).font(.headline)
                ForEach(feedback.requestThreads) { thread in
                    HostedDiscussionCard(thread: thread, session: session, browserURL: browserURL)
                }
            }
        }
    }

    private var unavailableFeedback: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(feedback.unavailableThreads) { thread in
                    let location = thread.root.anchor.map { HostedReviewWording.location($0) }
                    HostedDiscussionCard(thread: thread, location: location, session: session, browserURL: browserURL)
                }
                ForEach(feedback.unavailableDrafts) { draft in
                    HostedSavedDraftCard(draft: draft, location: draft.anchor.map { HostedReviewWording.location($0) },
                        needsMove: !session.canKeepDraftAnchor(draft), actions: draftActions)
                }
                if let browserURL { Link(HostedReviewWording.openInBrowser, destination: browserURL) }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 8) {
                Text(HostedReviewWording.outsideDiffFeedback)
                Text(feedback.unavailableThreads.count + feedback.unavailableDrafts.count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct HostedReviewDraftActions {
    let canEdit: Bool
    let browserURL: URL?
    let edit: (HostedDraft?) -> Void
    let move: (HostedDraft) -> Void
    let remove: (HostedDraft) -> Void

    func canFocus(_ action: HostedReviewDiffControl.Action, draft: HostedDraft) -> Bool {
        switch action {
        case .editDraft(let id), .deleteDraft(let id):
            id == draft.id && draft.requiresBrowser != true && canEdit
        case .draftLink(let id):
            id == draft.id && draft.requiresBrowser == true && browserURL != nil
        default:
            false
        }
    }
}

struct HostedSavedDraftCard: View {
    let draft: HostedDraft
    var location: String? = nil
    var needsMove = false
    let actions: HostedReviewDraftActions
    var rowFocus: HostedReviewDiffRowFocus? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(HostedReviewWording.draft).font(.caption.weight(.semibold))
                if let location {
                    Text(verbatim: location).font(.caption).foregroundStyle(.secondary)
                }
            }
            HostedFeedbackText(source: draft.body)
            if draft.requiresBrowser == true {
                Text(HostedReviewWording.browserDraft).font(.callout).foregroundStyle(.secondary)
                if let browserURL = actions.browserURL {
                    Link(HostedReviewWording.openInBrowser, destination: browserURL)
                        .hostedDiffFocus(.draftLink(draft.id), in: rowFocus)
                }
            } else {
                if needsMove {
                    Text(HostedReviewWording.staleDraft).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    if needsMove {
                        Button(HostedReviewWording.reanchor) { actions.move(draft) }
                    } else {
                        Button(HostedReviewWording.editDraft) { actions.edit(draft) }
                            .hostedDiffFocus(.editDraft(draft.id), in: rowFocus,
                                enabled: actions.canFocus(.editDraft(draft.id), draft: draft))
                    }
                    Button(HostedReviewWording.deleteDraft, role: .destructive) { actions.remove(draft) }
                        .hostedDiffFocus(.deleteDraft(draft.id), in: rowFocus,
                            enabled: actions.canFocus(.deleteDraft(draft.id), draft: draft))
                }
                .disabled(!actions.canEdit)
                .controlSize(.small)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: 6))
    }
}

struct HostedDiscussionCard: View {
    struct Controls {
        let actions: HostedThreadActions?
        let desired: Bool
        let offersResolution: Bool
        let replyEnabled: Bool
        let resolutionEnabled: Bool
        let browserURL: URL?

        @MainActor init(thread: HostedReviewInlineFeedback.Thread, session: HostedReviewSession, browserURL: URL?) {
            let actions = session.snapshot?.request.isOpen == true ? thread.actions : nil
            let desired = actions?.resolution?.isResolved == false
            let offersResolution = actions?.canSetResolved(desired) == true
            self.actions = actions
            self.desired = desired
            self.offersResolution = offersResolution
            replyEnabled = actions.map { session.canReply(to: $0) } ?? false
            resolutionEnabled = actions.map { session.canSetThreadResolved(desired, on: $0) } ?? false
            self.browserURL = offersResolution ? nil : browserURL
        }

        func canFocus(_ action: HostedReviewDiffControl.Action, threadID: String) -> Bool {
            switch action {
            case .reply(let id): id == threadID && replyEnabled
            case .resolution(let id, let requested): id == threadID && requested == desired && offersResolution && resolutionEnabled
            case .discussionLink(let id): id == threadID && browserURL != nil
            default: false
            }
        }
    }

    let thread: HostedReviewInlineFeedback.Thread
    var location: String? = nil
    let session: HostedReviewSession
    let browserURL: URL?
    var rowFocus: HostedReviewDiffRowFocus? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let location {
                Text(verbatim: location).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(thread.notes) { note in
                if note.id != thread.root.id { Divider() }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: note.author).font(.callout.weight(.medium))
                        if note.id == thread.root.id && thread.root.isOutdated {
                            Text(HostedReviewWording.olderRevision).font(.caption).foregroundStyle(.secondary)
                        }
                        if note.id == thread.root.id && thread.actions?.resolution?.isResolved == true {
                            Text(HostedReviewWording.resolvedDiscussion).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    HostedDiscussionText(source: note.body)
                }
            }
            threadControls
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: 6))
    }

    private var threadControls: some View {
        let controls = Controls(thread: thread, session: session, browserURL: browserURL)
        return HStack(spacing: 8) {
            if let actions = controls.actions {
                Button(HostedReviewWording.reply) { session.beginThreadReply(to: actions) }
                    .disabled(!controls.replyEnabled)
                    .hostedDiffFocus(.reply(thread.id), in: rowFocus, enabled: controls.replyEnabled)
                if controls.offersResolution {
                    Button(controls.desired ? HostedReviewWording.resolveDiscussion : HostedReviewWording.reopenDiscussion) {
                        Task { await session.setThreadResolved(controls.desired, on: actions) }
                    }
                    .disabled(!controls.resolutionEnabled)
                    .hostedDiffFocus(.resolution(thread.id, controls.desired), in: rowFocus, enabled: controls.resolutionEnabled)
                }
            }
            if let browserURL = controls.browserURL {
                Link(HostedReviewWording.openInBrowser, destination: browserURL).font(.caption)
                    .hostedDiffFocus(.discussionLink(thread.id), in: rowFocus)
            }
        }
        .controlSize(.small)
    }
}

struct HostedReviewRecoveryView: View {
    let session: HostedReviewSession
    let draftActions: HostedReviewDraftActions
    @State private var discardingRecovery = false

    static func isAvailable(for session: HostedReviewSession) -> Bool {
        session.needsReconciliation || !session.replyRecoveries.isEmpty || !session.recoveryDrafts.isEmpty
            || session.canRetryApproval || session.presentedSubmission?.message != nil || session.presentedSubmission?.verdictApplied == false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = session.presentedSubmission?.message {
                Text(verbatim: message)
            }
            if session.presentedSubmission?.verdictApplied == false, !session.needsReconciliation, let url = draftActions.browserURL {
                Link(HostedReviewWording.openInBrowser, destination: url)
            }
            if session.canRetryApproval {
                Button(HostedReviewWording.retryApproval) { session.prepareSubmission(approvalOnly: true) }
            }
            HostedReviewThreadResults(session: session, browserURL: draftActions.browserURL)
            if !session.recoveryDrafts.isEmpty {
                DisclosureGroup(HostedReviewWording.recoveryDrafts) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(HostedReviewWording.recoveryDraftExplanation).font(.callout).foregroundStyle(.secondary)
                        ForEach(Array(session.recoveryDrafts.enumerated()), id: \.offset) { entry in
                            recoveryDraft(entry.element)
                        }
                        Button(HostedReviewWording.discardRecoveryDrafts, role: .destructive) { discardingRecovery = true }
                            .disabled(session.needsReconciliation || session.isReading)
                    }
                }
            }
        }
        .alert(HostedReviewWording.discardRecoveryPrompt, isPresented: $discardingRecovery) {
            Button(HostedReviewWording.discardRecoveryDrafts, role: .destructive) { session.clearRecoveryDrafts() }
            Button(HostedReviewWording.cancel, role: .cancel) {}
        }
    }

    private func recoveryDraft(_ draft: HostedDraft) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HostedDraftText(draft: draft)
            if draft.requiresBrowser != true {
                let copy = HostedDraft(id: "", body: draft.body, anchor: draft.anchor, revision: draft.revision)
                if session.canKeepDraftAnchor(draft) {
                    Button(HostedReviewWording.useRecoveryCopy) { draftActions.edit(copy) }
                        .disabled(!session.canEdit)
                } else {
                    Button(HostedReviewWording.moveRecoveryCopy) { draftActions.move(copy) }
                        .disabled(!session.canEdit)
                }
            }
        }
    }
}

struct HostedReviewThreadResults: View {
    let session: HostedReviewSession
    let browserURL: URL?
    var copy: (String) -> Void = { Clipboard.copy($0) }
    @State private var discarding: HostedReplyRecovery?

    var body: some View {
        Group {
            if session.needsReconciliation {
                VStack(alignment: .leading, spacing: 6) {
                    if let attempt = session.resolutionAttempt {
                        Text(verbatim: HostedReviewWording.resolutionAttempt(attempt))
                            .font(.callout.weight(.medium))
                            .textSelection(.enabled)
                    }
                    Text(HostedReviewWording.inspectOutcome)
                    if let browserURL { Link(HostedReviewWording.openInBrowser, destination: browserURL) }
                    Button(HostedReviewWording.acknowledgeOutcome) { session.acknowledgeReconciliation() }
                        .disabled(!session.reconciled)
                }
            }
            if !session.replyRecoveries.isEmpty {
                DisclosureGroup(HostedReviewWording.replyRecoveries) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(HostedReviewWording.replyRecoveryExplanation).font(.callout).foregroundStyle(.secondary)
                        ForEach(session.replyRecoveries) { recovery in
                            recoveryCard(recovery)
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
        .alert(HostedReviewWording.discardReplyCopyPrompt, isPresented: Binding(
            get: { discarding != nil }, set: { if !$0 { discarding = nil } }
        ), presenting: discarding) { recovery in
            Button(HostedReviewWording.confirmDiscardReplyCopy, role: .destructive) {
                session.clearReplyRecovery(recovery.id)
            }
            Button(HostedReviewWording.cancel, role: .cancel) {}
        }
    }

    private func recoveryCard(_ recovery: HostedReplyRecovery) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: HostedReviewWording.discussionTarget(recovery.target))
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(verbatim: recovery.body).textSelection(.enabled)
            HStack {
                Button(HostedReviewWording.copyReply) { copy(recovery.body) }
                Button(HostedReviewWording.discardReplyCopy, role: .destructive) { discarding = recovery }
                    .disabled(session.needsReconciliation || session.isReading)
            }
            .controlSize(.small)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .contain)
    }
}

struct HostedDraftEditor: View {
    struct Context: Identifiable {
        let id = UUID()
        let project: HostedProject
        let connection: HostedConnection
        let number: Int
        let revision: HostedRevision
        let draft: HostedDraft?
        let anchor: HostedLineAnchor?
    }

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var feedbackBlocksSave = false
    @State private var isSaving = false
    @State private var refused = false

    let session: HostedReviewSession
    let context: Context
    let saved: () -> Void

    init(session: HostedReviewSession, context: Context, saved: @escaping () -> Void) {
        self.session = session
        self.context = context
        self.saved = saved
        _text = State(initialValue: context.draft?.body ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(context.draft == nil ? HostedReviewWording.addComment : HostedReviewWording.editDraft).font(.headline)
            Text(verbatim: HostedReviewWording.location(context.anchor)).foregroundStyle(.secondary)
            HostedFeedbackEditor(source: $text, blocksSubmission: $feedbackBlocksSave,
                title: HostedReviewWording.draft, prompt: HostedReviewWording.draftPrompt,
                height: 145, focusesOnOpen: true)
                .id(context.id)
                .disabled(isSaving)
            if refused || !matches {
                Text(draftIssue)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                if isSaving { ProgressView().controlSize(.small) }
                Spacer()
                Button(HostedReviewWording.cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button(HostedReviewWording.saveDraft) { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(16)
        .frame(width: 500)
        .interactiveDismissDisabled(isSaving)
    }

    private var canSave: Bool {
        !isSaving && matches && session.canEdit && !feedbackBlocksSave
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var draftIssue: String {
        if let issue = session.issue, refused {
            return HostedReviewWording.issue(issue, provider: context.project.provider)
        }
        if !matches { return HostedReviewWording.error(HostedReviewError.revisionChanged) }
        return HostedReviewWording.invalidDraft
    }

    private var matches: Bool {
        session.project == context.project && session.connection == context.connection && session.number == context.number
            && session.snapshot?.revision == context.revision
    }

    private func save() async {
        guard canSave else { return }
        isSaving = true
        defer { isSaving = false }
        let original = context.draft.flatMap { $0.id.isEmpty ? nil : $0 }
        if await session.saveDraft(body: text, anchor: context.anchor, editing: original) {
            saved()
            dismiss()
        } else {
            refused = true
        }
    }
}

struct HostedReviewConfirmationView: View {
    let confirmation: HostedReviewSession.Confirmation
    let post: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(HostedReviewWording.confirm).font(.headline)
            LabeledContent(HostedReviewWording.project, value: HostedReviewWording.projectLabel(confirmation.project))
            LabeledContent(HostedReviewWording.account, value: HostedReviewWording.accountLabel(confirmation.connection))
            LabeledContent(HostedReviewWording.request,
                value: HostedReviewWording.requestNumber(confirmation.number, provider: confirmation.project.provider))
            LabeledContent(HostedReviewWording.verdict, value: HostedReviewWording.verdictName(confirmation.verdict))
            HostedReviewRevisionView(revision: confirmation.revision, expanded: true)
            let postsFeedback = confirmation.verdict != .approve || !confirmation.drafts.isEmpty
                || !confirmation.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Text(HostedReviewWording.draftScope(provider: confirmation.project.provider,
                count: confirmation.drafts.count, approvalOnly: confirmation.approvalOnly, postsFeedback: postsFeedback))
            if !confirmation.summary.isEmpty || !confirmation.drafts.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !confirmation.summary.isEmpty {
                            Text(HostedReviewWording.summary).font(.headline)
                            HostedFeedbackText(source: confirmation.summary)
                        }
                        ForEach(confirmation.drafts) { draft in
                            HostedDraftText(draft: draft)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 130, maxHeight: 230)
                .background(.quaternary, in: .rect(cornerRadius: 6))
            }
            HStack {
                Spacer()
                Button(HostedReviewWording.cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(confirmation.approvalOnly ? HostedReviewWording.approvalOnly : HostedReviewWording.post, action: post)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 580)
    }
}

private struct HostedDraftText: View {
    let draft: HostedDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: HostedReviewWording.location(draft.anchor)).font(.caption).foregroundStyle(.secondary)
            HostedFeedbackText(source: draft.body)
        }
    }
}
