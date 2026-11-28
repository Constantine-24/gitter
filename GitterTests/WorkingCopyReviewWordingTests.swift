import GitCore
import Testing

@testable import Gitter

struct WorkingCopyReviewWordingTests {
    @Test func namesTheLayerAndKindAndShowsTheSourceOnlyForTheRenameLayer() {
        let file = FileStatus(path: "new", originalPath: "dir/old\nname", staged: .renamed, unstaged: .modified)
        #expect(WorkingCopyReviewWording.summary(file, staged: true) == "Staged · Renamed")
        #expect(WorkingCopyReviewWording.summary(file, staged: false) == "Unstaged · Modified")
        #expect(WorkingCopyReviewWording.source(file, staged: true) == "Renamed from dir/old⏎name")
        #expect(WorkingCopyReviewWording.source(file, staged: false) == nil)
        #expect(WorkingCopyReviewWording.reviewChanges == "Review Changes")
        #expect(WorkingCopyReviewWording.noText == "No text changes")
    }

    @Test func describesSpecialEntriesWithoutTryingToRenderHunks() {
        let nested = FileStatus(path: "nested/", originalPath: nil, staged: nil, unstaged: .untracked, isNestedRepository: true)
        let sub = FileStatus(path: "vendor", originalPath: nil, staged: .modified, unstaged: nil, isSubmodule: true)
        let conflict = FileStatus(path: "file", originalPath: nil, staged: .unmerged, unstaged: .unmerged)
        #expect(WorkingCopyReviewWording.special(nested, staged: false) == "Nested Git repository")
        #expect(WorkingCopyReviewWording.special(sub, staged: true) == "Submodule")
        #expect(WorkingCopyReviewWording.special(conflict, staged: false) == "Unresolved conflict")
    }
}
