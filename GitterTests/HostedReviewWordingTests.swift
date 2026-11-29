import Testing

@testable import Gitter

struct HostedReviewWordingTests {
    @Test func credentialFailureOffersSettingsEvenForASavedConnection() {
        #expect(HostedReviewWording.offersSettings(for: .review(.credentials)))
        #expect(HostedReviewWording.offersSettings(for: .http(401)))
        #expect(!HostedReviewWording.offersSettings(for: .http(403)))
    }

    @Test func gitLabConfirmationDescribesTheExactSharedDraftScope() {
        #expect(HostedReviewWording.draftScope(provider: .gitLab, count: 2, approvalOnly: false)
            == "Publish all 2 drafts saved for this GitLab account on this merge request, including any saved in the browser.")
        #expect(HostedReviewWording.draftScope(provider: .gitLab, count: 0, approvalOnly: false)
            == "The GitLab account currently has no saved drafts on this merge request. If any appear before posting, Gitter will ask you to review them.")
    }

    @Test func approvalRetryAndGitHubConfirmationHaveDifferentScopes() {
        #expect(HostedReviewWording.draftScope(provider: .gitLab, count: 0, approvalOnly: true)
            == "Retry approval for this revision. Previously published feedback will stay as posted.")
        #expect(HostedReviewWording.draftScope(provider: .gitHub, count: 1, approvalOnly: false)
            == "Post 1 inline comment from Gitter.")
    }
}
