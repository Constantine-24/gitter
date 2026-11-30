import SwiftUI

struct HostedThreadReplySheet: View {
    let session: HostedReviewSession
    let context: HostedReviewSession.ThreadReply

    @State private var text = ""
    @State private var feedbackBlocksPost = false
    @State private var isPosting = false
    @State private var refused = false
    @State private var discarding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(HostedReviewWording.replyTitle).font(.headline)
            Text(verbatim: HostedReviewWording.discussionTarget(context.actions.target))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HostedFeedbackEditor(source: $text, blocksSubmission: $feedbackBlocksPost,
                title: HostedReviewWording.replyEditor, prompt: HostedReviewWording.replyPrompt,
                height: 145, focusesOnOpen: true)
                .disabled(isBusy)
            if refused || session.presentedIssue == .replyEditorOpen {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                if isBusy {
                    ProgressView().controlSize(.small).accessibilityLabel(HostedReviewWording.postingReply)
                }
                Spacer()
                Button(HostedReviewWording.cancel, action: requestClose)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isBusy)
                Button(HostedReviewWording.postReply, action: post)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canPost)
            }
        }
        .padding(16)
        .frame(width: 500)
        .interactiveDismissDisabled()
        .onExitCommand(perform: requestClose)
        .alert(HostedReviewWording.discardReplyPrompt, isPresented: $discarding) {
            Button(HostedReviewWording.keepEditingReply, role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            Button(HostedReviewWording.discardReply, role: .destructive) {
                session.cancelThreadReply(context)
            }
        }
    }

    private var isBusy: Bool { isPosting || session.isWriting }

    private var canPost: Bool {
        !isBusy && session.canPostThreadReply && !feedbackBlocksPost
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var issue: String {
        guard let issue = session.presentedIssue else { return HostedReviewWording.replyNotPosted }
        if issue == .draftStorage { return HostedReviewWording.replyStorage }
        return HostedReviewWording.issue(issue, provider: context.actions.target.project.provider)
    }

    private func requestClose() {
        guard !isBusy, session.threadReply?.id == context.id else { return }
        if !text.isEmpty || feedbackBlocksPost {
            discarding = true
        } else {
            session.cancelThreadReply(context)
        }
    }

    private func post() {
        guard canPost else { return }
        isPosting = true
        refused = false
        let submitted = text
        Task {
            refused = !(await session.postThreadReply(submitted, presented: context))
            isPosting = false
        }
    }
}
