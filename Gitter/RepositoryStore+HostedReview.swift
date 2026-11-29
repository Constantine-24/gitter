import Foundation

extension RepositoryStore {
    var canEnterHostedReview: Bool {
        root != nil && snapshot != nil && activeSheet == nil && resolverFocus == nil
            && workingCopyReview == nil && hostedReview == nil
            && !isClosed && !isHidden && !isTerminating && !isMutating && remoteActivity?.kind != .pull
    }

    func enterHostedReview(services: HostedReviewServices) {
        guard canEnterHostedReview, let snapshot else { return }
        hostedReview = HostedReviewSession(remotes: snapshot.refs.remotes, services: services) { [weak self] in
            guard let self else { return false }
            return activeSheet == nil && !isClosed && !isHidden && !isTerminating
                && !(registry === AppModel.windows && QuitFlow.isUnderWay)
        }
    }

    func leaveHostedReview() {
        guard let hostedReview, hostedReview.confirmation == nil, !refuseHostedReviewInterruption() else { return }
        cancelHostedReview()
    }

    func refreshHostedReview() { hostedReview?.refresh() }

    func cancelHostedReview() {
        hostedReview?.cancelRead()
        hostedReview = nil
    }

    var isHostedReviewWriting: Bool { hostedReview?.isWriting == true }

    @discardableResult
    func refuseHostedReviewInterruption() -> Bool {
        guard let hostedReview else { return false }
        if hostedReview.isWriting {
            hostedReview.reportBusy()
            return true
        }
        if hostedReview.isDraftEditorOpen {
            hostedReview.reportDraftEditorOpen()
            return true
        }
        if hostedReview.hasUnsettledSummary {
            hostedReview.reportUnsettledSummary()
            return true
        }
        return hostedReview.requestLink != nil
    }
}
