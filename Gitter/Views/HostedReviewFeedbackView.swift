import SwiftUI

struct HostedReviewFeedbackView: View {
    @Bindable var session: HostedReviewSession
    let snapshot: HostedReviewSnapshot
    let browserURL: URL?
    let editDraft: (HostedDraft?) -> Void
    let moveDraft: (HostedDraft) -> Void

    @State private var deletion: HostedDraft?
    @State private var discardingRecovery = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                results
                drafts
                Divider()
                review
                Divider()
                discussions(HostedReviewWording.discussions, snapshot.discussions.filter { !$0.isOutdated })
                let older = snapshot.discussions.filter(\.isOutdated)
                if !older.isEmpty {
                    Divider()
                    discussions(HostedReviewWording.outdatedDiscussions, older)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert(HostedReviewWording.deletePrompt, isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { draft in
            Button(HostedReviewWording.deleteDraft, role: .destructive) {
                Task { await session.deleteDraft(draft) }
            }
            Button(HostedReviewWording.cancel, role: .cancel) {}
        } message: { draft in
            Text(verbatim: HostedReviewWording.location(draft.anchor))
        }
        .alert(HostedReviewWording.discardRecoveryPrompt, isPresented: $discardingRecovery) {
            Button(HostedReviewWording.discardRecoveryDrafts, role: .destructive) { session.clearRecoveryDrafts() }
            Button(HostedReviewWording.cancel, role: .cancel) {}
        }
    }

    @ViewBuilder private var results: some View {
        if let outcome = session.submission {
            VStack(alignment: .leading, spacing: 6) {
                if let message = outcome.message {
                    Text(verbatim: message)
                } else if outcome.feedbackPublished {
                    Text(outcome.verdictApplied ? HostedReviewWording.feedbackPublished : HostedReviewWording.feedbackOnly)
                } else {
                    Text(outcome.verdictApplied ? HostedReviewWording.verdictApplied : HostedReviewWording.reviewUnconfirmed)
                }
                if !outcome.verdictApplied, let browserURL {
                    Link(HostedReviewWording.openInBrowser, destination: browserURL)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: .rect(cornerRadius: 6))
        }
        if session.canRetryApproval {
            Button(HostedReviewWording.retryApproval) { session.prepareSubmission(approvalOnly: true) }
        }
        if session.needsReconciliation {
            VStack(alignment: .leading, spacing: 6) {
                Text(HostedReviewWording.inspectOutcome)
                if let browserURL { Link(HostedReviewWording.openInBrowser, destination: browserURL) }
                Button(HostedReviewWording.acknowledgeOutcome) { session.acknowledgeReconciliation() }
                    .disabled(!session.reconciled)
            }
        }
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

    private func recoveryDraft(_ draft: HostedDraft) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HostedDraftText(draft: draft)
            if draft.requiresBrowser != true {
                let copy = HostedDraft(id: "", body: draft.body, anchor: draft.anchor, revision: draft.revision)
                if session.canKeepDraftAnchor(draft) {
                    Button(HostedReviewWording.useRecoveryCopy) { editDraft(copy) }
                        .disabled(!session.canEdit)
                } else {
                    Button(HostedReviewWording.moveRecoveryCopy) { moveDraft(copy) }
                        .disabled(!session.canEdit)
                }
            }
        }
    }

    private var drafts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HostedReviewWording.drafts).font(.headline)
            if session.drafts.isEmpty {
                Text(HostedReviewWording.nonePending).foregroundStyle(.secondary)
            }
            ForEach(session.drafts) { draft in
                VStack(alignment: .leading, spacing: 6) {
                    HostedDraftText(draft: draft)
                    if draft.requiresBrowser == true {
                        Text(HostedReviewWording.browserDraft).font(.callout).foregroundStyle(.secondary)
                        if let browserURL { Link(HostedReviewWording.openInBrowser, destination: browserURL) }
                    } else {
                        let stale = !session.canKeepDraftAnchor(draft)
                        if stale {
                            Text(HostedReviewWording.staleDraft).font(.callout).foregroundStyle(.secondary)
                        }
                        HStack {
                            if stale {
                                Button(HostedReviewWording.reanchor) { moveDraft(draft) }
                            } else {
                                Button(HostedReviewWording.editDraft) { editDraft(draft) }
                            }
                            Button(HostedReviewWording.deleteDraft, role: .destructive) { deletion = draft }
                        }
                        .disabled(!session.canEdit)
                        .controlSize(.small)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: .rect(cornerRadius: 6))
            }
            if session.project?.provider == .gitLab {
                Button(HostedReviewWording.addComment) { editDraft(nil) }
                    .disabled(!session.canEdit)
            }
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 6) {
            if snapshot.supportsSummary || !session.summary.isEmpty {
                Text(HostedReviewWording.summary).font(.headline)
                TextEditor(text: $session.summary)
                    .font(.body)
                    .frame(minHeight: 70, maxHeight: 110)
                    .padding(4)
                    .overlay { RoundedRectangle(cornerRadius: 5).stroke(.quaternary) }
                    .accessibilityLabel(HostedReviewWording.summary)
                    .disabled(!session.canEdit)
            }
            if !snapshot.supportsSummary {
                Text(HostedReviewWording.summaryUnsupported).font(.callout).foregroundStyle(.secondary)
                if let browserURL { Link(HostedReviewWording.openInBrowser, destination: browserURL) }
            }
            if !snapshot.verdicts.isEmpty {
                Picker(HostedReviewWording.verdict, selection: $session.verdict) {
                    ForEach([HostedVerdict.comment, .approve, .requestChanges].filter(snapshot.verdicts.contains), id: \.self) { verdict in
                        Text(HostedReviewWording.verdictName(verdict)).tag(verdict)
                    }
                }
                .disabled(!session.canEdit)
            }
            if snapshot.verdicts.count < 3, snapshot.request.isOpen {
                Text(HostedReviewWording.limitedVerdicts).font(.callout).foregroundStyle(.secondary)
            }
            Button(HostedReviewWording.reviewAndPost) { session.prepareSubmission() }
                .disabled(!session.canPrepareSubmission)
        }
    }

    private func discussions(_ title: String, _ items: [HostedDiscussion]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if items.isEmpty {
                Text(HostedReviewWording.noDiscussions).foregroundStyle(.secondary)
            }
            ForEach(items) { discussion in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: discussion.author).font(.callout.weight(.medium))
                    Text(verbatim: HostedReviewWording.location(discussion.anchor)).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: discussion.body).textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: .rect(cornerRadius: 6))
            }
        }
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
    @FocusState private var focused: Bool
    @State private var text = ""
    @State private var isSaving = false
    @State private var refused = false

    let session: HostedReviewSession
    let context: Context
    let saved: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(context.draft == nil ? HostedReviewWording.addComment : HostedReviewWording.editDraft).font(.headline)
            Text(verbatim: HostedReviewWording.location(context.anchor)).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .padding(4)
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(.quaternary) }
                .focused($focused)
                .accessibilityLabel(HostedReviewWording.draft)
                .frame(height: 145)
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
                    .disabled(isSaving || !matches || !session.canEdit || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 500)
        .interactiveDismissDisabled(isSaving)
        .onAppear { text = context.draft?.body ?? ""; focused = true }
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
        guard matches, !isSaving else { return }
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
                            Text(verbatim: confirmation.summary).textSelection(.enabled)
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
            Text(verbatim: draft.body).textSelection(.enabled)
        }
    }
}
