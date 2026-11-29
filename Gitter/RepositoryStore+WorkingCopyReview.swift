import Foundation
import GitCore
import Observation

enum WorkingCopyReviewLayer: Equatable {
    case absent, loading, loaded([FileDiff]), failed(String)
}

@Observable @MainActor
final class WorkingCopyReviewState {
    var tree = WorkingCopyReviewTree(files: [])
    var selectedID: Data?
    var filesError: String?
    var isLoadingFiles = true
    var staged = WorkingCopyReviewLayer.absent
    var unstaged = WorkingCopyReviewLayer.absent
    var stagedSyntax: DiffSyntax.Colours = [:]
    var unstagedSyntax: DiffSyntax.Colours = [:]

    fileprivate var hasLoadedFiles = false
    @ObservationIgnored var filesTask: Task<Void, Never>?
    @ObservationIgnored var stagedTask: Task<Void, Never>?
    @ObservationIgnored var unstagedTask: Task<Void, Never>?

    fileprivate func cancelLayers() {
        stagedTask?.cancel()
        unstagedTask?.cancel()
        stagedTask = nil
        unstagedTask = nil
        staged = .absent
        unstaged = .absent
        stagedSyntax = [:]
        unstagedSyntax = [:]
    }
}

extension RepositoryStore {
    var canBeginWorkingCopyReview: Bool {
        root != nil && selection == .workingCopy && activeSheet == nil && resolverFocus == nil
            && workingCopyReview == nil && hostedReview == nil && !isClosed && !isHidden && !isTerminating && !isMutating
    }

    func beginWorkingCopyReview() {
        guard canBeginWorkingCopyReview else { return }
        detailTask?.cancel()
        diffTask?.cancel()
        diffSyntaxTask?.cancel()
        conflictTask?.cancel()
        cancelCopyAllChanges()
        workingCopyReview = WorkingCopyReviewState()
        retryWorkingCopyReview()
    }

    func endWorkingCopyReview() {
        guard workingCopyReview != nil else { return }
        cancelWorkingCopyReview()
        loadDetail()
    }

    func cancelWorkingCopyReview() {
        workingCopyReview?.filesTask?.cancel()
        workingCopyReview?.cancelLayers()
        workingCopyReview = nil
    }

    /// Reuses the selection at the time the file list lands. A click made during a
    /// refresh belongs to the new list too, provided that path still exists.
    func retryWorkingCopyReview() {
        guard let review = workingCopyReview, let root else { return }
        review.filesTask?.cancel()
        review.isLoadingFiles = true
        review.filesError = nil
        review.filesTask = Task {
            do {
                let files = try await backend.workingCopyReviewFiles(at: root)
                guard !Task.isCancelled, workingCopyReview === review, self.root == root else { return }
                let tree = WorkingCopyReviewTree(files: files)
                let file: WorkingCopyReviewFile?
                if review.hasLoadedFiles {
                    file = review.selectedID.flatMap(tree.file(id:))
                } else {
                    file = selectedPath.flatMap { tree.file(id: Data($0.utf8)) } ?? tree.firstFile
                }
                review.hasLoadedFiles = true
                review.tree = tree
                loadReviewFile(file, in: review, at: root)
            } catch {
                guard !Task.isCancelled, workingCopyReview === review, self.root == root else { return }
                review.filesError = Self.describe(error)
            }
            review.isLoadingFiles = false
        }
    }

    func selectWorkingCopyReviewFile(_ id: Data) {
        guard let review = workingCopyReview, let root, review.selectedID != id,
            let file = review.tree.file(id: id) else { return }
        loadReviewFile(file, in: review, at: root)
    }

    private func loadReviewFile(_ file: WorkingCopyReviewFile?, in review: WorkingCopyReviewState, at root: URL) {
        review.cancelLayers()
        review.selectedID = file?.id
        guard let file else { return }
        review.stagedTask = loadReviewLayer(file.staged, staged: true, id: file.id, in: review, at: root)
        review.unstagedTask = loadReviewLayer(file.unstaged, staged: false, id: file.id, in: review, at: root)
    }

    private func loadReviewLayer(
        _ status: FileStatus?, staged: Bool, id: Data, in review: WorkingCopyReviewState, at root: URL
    ) -> Task<Void, Never>? {
        guard let status, !status.involvesSubmodule(staged: staged), !status.isNestedRepository, !isUnmerged(status) else { return nil }
        let layer = staged ? \WorkingCopyReviewState.staged : \.unstaged
        let syntax = staged ? \WorkingCopyReviewState.stagedSyntax : \.unstagedSyntax
        review[keyPath: layer] = .loading
        return Task {
            do {
                let diffs = try await backend.workingCopyReviewDiff(at: root, file: status, staged: staged)
                guard !Task.isCancelled, self.root == root, workingCopyReview === review, review.selectedID == id
                else { return }
                review[keyPath: layer] = .loaded(diffs)
                let colours = await DiffSyntax.reviewColours(for: diffs)
                guard !Task.isCancelled, self.root == root, workingCopyReview === review, review.selectedID == id
                else { return }
                review[keyPath: syntax] = colours
            } catch {
                guard !Task.isCancelled, self.root == root, workingCopyReview === review, review.selectedID == id
                else { return }
                if case WorkingCopyReviewError.patchTooLarge = error {
                    review[keyPath: layer] = .failed(WorkingCopyReviewWording.patchTooLarge)
                } else {
                    review[keyPath: layer] = .failed(Self.describe(error))
                }
            }
        }
    }
}
