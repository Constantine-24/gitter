import GitCore
import SwiftUI

/// A pull whose fetch found both sides with commits of their own: Merge or Rebase.
///
/// Rebase rewrites the user's commits, so neither answer is one keystroke away: Cancel holds
/// `.defaultAction` (Return leaves both branches alone), Escape closes, and the confirming
/// button — titled after the choice — carries no shortcut. The remembered choice is
/// preselected, and Merge when nothing is remembered: it is the answer that rewrites nothing.
///
struct PullSheet: View {
    let question: PullConfirmation
    private var review: PullReview { question.review }

    @Environment(RepositoryStore.self) private var store
    /// What the user has picked here, or nil while the sheet still shows the remembered mode —
    /// the same arrangement as `MergeSheet`, so cancelling leaves the remembered mode alone
    /// (the store records it only after the merge or rebase has run).
    @State private var chosen: PullMode?

    private var mode: PullMode { chosen ?? store.rememberedPullMode }

    private var staleReason: String? { store.pullReviewFailure.map(RemoteWording.pullReviewFailure) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(RemoteWording.pullSheetTitle(review.upstreamName))
                .font(.headline)

            Text(
                RemoteWording.pullSheetSummary(
                    branch: review.branchName, upstream: review.upstreamName, ahead: review.ahead, behind: review.behind)
            )
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)

            Picker(selection: Binding(get: { mode }, set: { chosen = $0 })) {
                option(.merge, RemoteWording.mergeExplanation(ahead: review.ahead, behind: review.behind))
                option(.rebase, RemoteWording.rebaseExplanation(ahead: review.ahead))
            } label: {
                EmptyView()
            }
            .pickerStyle(.radioGroup)

            if let line = staleReason ?? store.sheetBusyReason {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                // No shortcut: Return belongs to Cancel, and a rebase rewrites commits.
                let act: @MainActor () -> Void = { confirm() }
                Button(RemoteWording.pullModeTitle(mode), action: act)
                    .harnessButton(RemoteWording.pullModeTitle(mode), action: act)
                    .disabled(staleReason != nil || store.sheetBusyReason != nil)
                let cancel: @MainActor () -> Void = { store.activeSheet = nil }
                Button("Cancel", action: cancel)
                    .harnessButton("Cancel", action: cancel)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        // Escape: Cancel already holds `.defaultAction`, and a button carries only one.
        .onExitCommand { store.activeSheet = nil }
    }

    /// One radio option: its title with its own explanation under it, so each answer carries
    /// its own sentence rather than the sheet explaining only the selected one.
    private func option(_ mode: PullMode, _ explanation: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(RemoteWording.pullModeTitle(mode))
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .tag(mode)
    }

    private func confirm() {
        guard store.sheetBusyReason == nil else { return }
        store.confirmPull(mode, question: question)
    }
}
