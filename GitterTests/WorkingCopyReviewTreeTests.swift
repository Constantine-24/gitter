import Foundation
import GitCore
import Testing

@testable import Gitter

struct WorkingCopyReviewTreeTests {
    private func file(_ path: String, _ staged: ChangeKind? = nil, _ unstaged: ChangeKind? = .modified) -> FileStatus {
        FileStatus(path: path, originalPath: nil, staged: staged, unstaged: unstaged)
    }

    @Test func mergesLayersOfTheSameExactPath() throws {
        let deletion = file("same", .deleted, nil)
        let recreation = file("same", nil, .untracked)
        let tree = WorkingCopyReviewTree(files: [recreation, deletion])
        let leaf = try #require(tree.firstFile)
        #expect(tree.roots.count == 1)
        #expect(leaf.staged == deletion)
        #expect(leaf.unstaged == recreation)
    }

    @Test func keepsPrefixesAndByteDistinctNames() {
        let composed = "é"
        let decomposed = "e\u{301}"
        let tree = WorkingCopyReviewTree(files: [
            file("prefix", .deleted, nil), file("prefix/child"), file(composed), file(decomposed),
            file("nested/", nil, .untracked), file("prefix/\u{301}mark")
        ])
        #expect(tree.roots.count == 5)
        #expect(tree.roots.first?.children?.count == 2)
        #expect(tree.file(id: Data(composed.utf8))?.id == Data(composed.utf8))
        #expect(tree.file(id: Data(decomposed.utf8))?.id == Data(decomposed.utf8))
        #expect(tree.file(id: Data("prefix".utf8))?.path == "prefix")
        #expect(tree.file(id: Data("nested/".utf8))?.path == "nested/")
        #expect(tree.firstFile?.path == "prefix/child")
    }

    @Test func pathOnlyTreeKeepsByteDistinctHostedFiles() throws {
        let composed = "folder/é"
        let decomposed = "folder/e\u{301}"
        let tree = WorkingCopyReviewTree(paths: [composed, decomposed, "folder"])
        let children = try #require(tree.roots.first?.children)
        #expect(children.map(\.id) == [.file(Data(decomposed.utf8)), .file(Data(composed.utf8))])
        #expect(tree.roots.last?.id == .file(Data("folder".utf8)))
    }

    @Test func disclosureOpensTopLevelAndSelectedAncestorsAndPreservesManualChanges() {
        let tree = WorkingCopyReviewTree(files: [file("a/deep/file"), file("b/deep/file")])
        var disclosure = WorkingCopyReviewDisclosure()
        disclosure.update(tree, selection: Data("a/deep/file".utf8))
        #expect(disclosure.expanded == Set(["a", "a/deep", "b"].map { Data($0.utf8) }))
        disclosure.expanded.remove(Data("b".utf8))
        let refreshed = WorkingCopyReviewTree(files: [file("b/file"), file("c/file")])
        disclosure.update(refreshed, selection: nil)
        #expect(disclosure.expanded == [Data("c".utf8)])
    }

    @Test func selectingNestedRepositoryLeafKeepsItsSiblingFolderCollapsed() {
        let tree = WorkingCopyReviewTree(files: [
            file("outer/nest/tracked", .deleted, nil),
            FileStatus(path: "outer/nest/", originalPath: nil, staged: nil, unstaged: .untracked, isNestedRepository: true)
        ])
        var disclosure = WorkingCopyReviewDisclosure()
        disclosure.update(tree, selection: Data("outer/nest/tracked".utf8))
        disclosure.expanded.remove(Data("outer/nest".utf8))
        disclosure.update(tree, selection: Data("outer/nest/".utf8))
        #expect(disclosure.expanded == [Data("outer".utf8)])
    }
}
