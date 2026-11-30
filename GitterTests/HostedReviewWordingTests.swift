import Testing

@testable import Gitter

struct HostedReviewWordingTests {
    @Test func credentialFailureOffersSettingsEvenForASavedConnection() {
        #expect(HostedReviewWording.offersSettings(for: .review(.credentials)))
        #expect(HostedReviewWording.offersSettings(for: .http(401)))
        #expect(!HostedReviewWording.offersSettings(for: .http(403)))
    }

    @Test func gitLabConfirmationDescribesWhatGitLabPublishesAndTheCheckedCount() {
        for count in [0, 2] {
            let scope = HostedReviewWording.draftScope(
                provider: .gitLab, count: count, approvalOnly: false, postsFeedback: true)
            #expect(scope.contains("every draft pending for this account on this merge request when it processes the review"))
            #expect(scope.contains("drafts added after Gitter’s final check"))
            #expect(scope.contains("Gitter found \(count) pending drafts."))
        }
    }

    @Test func gitLabBareApprovalDoesNotPublishPendingDrafts() {
        #expect(HostedReviewWording.draftScope(provider: .gitLab, count: 0, approvalOnly: false, postsFeedback: false)
            == "Approve this revision only. GitLab will keep pending drafts for a future review.")
    }

    @Test func approvalRetryAndGitHubConfirmationHaveDifferentScopes() {
        #expect(HostedReviewWording.draftScope(provider: .gitLab, count: 0, approvalOnly: true, postsFeedback: false)
            == "Retry approval for this revision. Previously published feedback will stay as posted.")
        #expect(HostedReviewWording.draftScope(provider: .gitHub, count: 1, approvalOnly: false, postsFeedback: true)
            == "Post 1 inline comment from Gitter.")
    }

    @Test func replySheetGuidesUsersThroughRefreshWhileProtectingTheirText() {
        for cause in [HostedReviewError.threadChanged, .revisionChanged] {
            #expect(HostedReviewWording.replyIssue(.review(cause), provider: .gitHub)
                == "Copy your reply text, close this sheet, and refresh the review before trying again.")
        }
        #expect(HostedReviewWording.replyIssue(.reconcile, provider: .gitHub) ==
            "Copy your reply text, close this sheet, and refresh the review. Check the discussion in your browser and choose I Checked the Outcome before starting a new reply.")
    }

    @Test func discussionOutcomesReportTheConfirmedAction() {
        #expect(HostedReviewWording.threadOutcome(.replyPosted) == "Reply posted.")
        #expect(HostedReviewWording.threadOutcome(.resolved) == "Discussion resolved.")
        #expect(HostedReviewWording.threadOutcome(.reopened) == "Discussion reopened.")
    }
}
