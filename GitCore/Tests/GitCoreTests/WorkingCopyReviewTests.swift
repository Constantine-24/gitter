import Foundation
import Testing
@testable import GitCore

@Suite struct WorkingCopyReviewTests {
    private let backend = CLIGitBackend()

    @Test func listsEveryNonIgnoredLeafAndKeepsBothRecordsForARecreatedPath() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        try repo.write(".gitignore", "*.ignored\n")
        try repo.write("gone", "original\n")
        try await repo.commitAll("base")
        try await repo.git(["rm", "gone"])
        try repo.write("gone", "recreated\n")
        try repo.write(".agents/deep/[leaf]", "new\n")
        try repo.write(".agents/deep/file.ignored", "ignored\n")
        try repo.write("nested/inside", "nested\n")
        try await repo.git(["-C", "nested", "init", "-q"])
        try await repo.git(["config", "status.showUntrackedFiles", "no"])
        let index = repo.root.appendingPathComponent(".git/index")
        let indexBefore = try Data(contentsOf: index)
        let objects = try await repo.git(["count-objects", "-v"])

        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        #expect(files.map(\.path).sorted() == [".agents/deep/[leaf]", "gone", "gone", "nested/"])
        #expect(files.first(where: \.isNestedRepository)?.path == "nested/")
        let deletion = try #require(files.first { $0.path == "gone" && $0.staged == .deleted })
        let recreation = try #require(files.first { $0.path == "gone" && $0.isUntracked })
        let old = try await backend.workingCopyReviewDiff(at: repo.root, file: deletion, staged: true)
        let new = try await backend.workingCopyReviewDiff(at: repo.root, file: recreation, staged: false)
        #expect(old.first?.hunks.first?.lines.map(\.text) == ["original"])
        #expect(new.first?.hunks.first?.lines.map(\.text) == ["recreated"])
        #expect(try Data(contentsOf: index) == indexBefore)
        #expect(try await repo.git(["count-objects", "-v"]) == objects)
    }

    @Test(arguments: [true, false])
    func readsBothLiteralRenameEndpointsOnlyOnTheRenamedSide(staged: Bool) async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        try repo.write("old", "original\n")
        try await repo.commitAll("base")
        try await repo.git(["config", "status.renames", "false"])
        try await repo.git(["config", "diff.renames", "false"])
        let destination = ":[new]*"
        if staged {
            try await repo.git(["mv", "--", "old", destination])
            try repo.write(destination, "changed again\n")
            try repo.write("old", "unrelated\n")
        } else {
            try FileManager.default.moveItem(at: repo.root.appendingPathComponent("old"),
                                             to: repo.root.appendingPathComponent(destination))
            try await repo.git(["--literal-pathspecs", "add", "-N", "--", destination])
        }
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        let record = try #require(files.first { $0.path == destination && $0.originalPath == "old" })
        let patch = try await backend.workingCopyReviewDiff(at: repo.root, file: record, staged: staged)
        #expect(patch.map(\.kind) == [.renamed])
        #expect(patch.first?.oldPath == "old")
        #expect(patch.first?.newPath == destination)
        if staged {
            let unstaged = try await backend.workingCopyReviewDiff(at: repo.root, file: record, staged: false)
            #expect(unstaged.map(\.kind) == [.modified])
            #expect(unstaged.first?.hunks.first?.lines.last?.text == "changed again")
        }
    }

    @Test func emptyBinaryAndLiteralDashRemainDistinctFromAnUnchangedFile() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        try repo.write("empty", "")
        try repo.write("-", "dash\n")
        try Data([0, 255]).write(to: repo.root.appendingPathComponent("binary"))
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        for (path, binary) in [("empty", false), ("binary", true), ("-", false)] {
            let record = try #require(files.first { $0.path == path })
            let diff = try await backend.workingCopyReviewDiff(at: repo.root, file: record, staged: false)
            #expect(diff.map(\.kind) == [.added])
            #expect(diff.first?.displayPath == path)
            #expect(diff.first?.isBinary == binary)
            if path == "-" { #expect(diff.first?.hunks.first?.lines.first?.text == "dash") }
            else { #expect(diff.first?.hunks.isEmpty == true) }
        }
    }

    @Test func refusesStaleUntrackedFileThatBecameADirectory() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        try repo.write("file", "before\n")
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        let record = try #require(files.first)
        try FileManager.default.removeItem(at: repo.root.appendingPathComponent("file"))
        try repo.write("file/null", "private descendant\n")
        await #expect(throws: (any Error).self) {
            try await backend.workingCopyReviewDiff(at: repo.root, file: record, staged: false)
        }
    }
    @Test func statusRetainsByteDelimitersEvenBesideCombiningMarks() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        let staged = "\u{0301} first"
        let untracked = "\u{0301} second"
        try repo.write(staged, "stage me\n")
        try repo.write(untracked, "untracked\n")
        try await repo.git(["add", "--", staged])
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        #expect(Set(files.map { Data($0.path.utf8) }) == Set([Data(staged.utf8), Data(untracked.utf8)]))
    }

    @Test func untrackedDiffHonorsGitBinaryAttributes() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        let log = RecordingLog()
        let backend = CLIGitBackend(commandLog: log)
        try repo.write(".gitattributes", "*.asset diff\n")
        try repo.write("nested/.gitattributes", "*.asset -diff\n")
        try repo.write("nested/image.asset", "ascii bytes marked binary\n")
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        let record = try #require(files.first { $0.path == "nested/image.asset" })
        let diff = try await backend.workingCopyReviewDiff(at: repo.root, file: record, staged: false)
        #expect(diff.map(\.displayPath) == ["nested/image.asset"])
        #expect(diff.first?.isBinary == true)
        #expect(diff.first?.hunks.isEmpty == true)
        // Git before 2.51 accepts only two operands in --no-index mode.
        let command = try #require(log.all.last { $0.arguments.contains("--no-index") })
        let separator = try #require(command.arguments.firstIndex(of: "--"))
        #expect(command.arguments.dropFirst(separator + 1).count == 2)
    }

    @Test func reviewUsesTheSameCleanFilterAsGitStatusAndGitDiff() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        try repo.write(".gitattributes", "filtered filter=fixture\n")
        try repo.write("filtered", "unchanged bytes\n")
        try await repo.commitAll("base")
        try await repo.git(["config", "filter.fixture.clean", "sed 's/unchanged/filtered/'"])
        // Force a stat mismatch. The worktree bytes still equal the old blob, but Git
        // would stage different bytes now that this content filter is configured.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234)],
                                              ofItemAtPath: repo.root.appendingPathComponent("filtered").path)
        let ordinary = try await repo.git(["status", "--porcelain=v2", "-z"])
        #expect(StatusParser.parse(ordinary).files.contains { $0.path == "filtered" && $0.unstaged == .modified })
        let index = repo.root.appendingPathComponent(".git/index")
        let originalIndex = try Data(contentsOf: index)
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        let file = try #require(files.first { $0.path == "filtered" })
        let diff = try await backend.workingCopyReviewDiff(at: repo.root, file: file, staged: false)
        #expect(diff.first?.hunks.first?.lines.map(\.text) == ["unchanged bytes", "filtered bytes"])
        #expect(try Data(contentsOf: index) == originalIndex)
        #expect(try Data(contentsOf: repo.root.appendingPathComponent("filtered")) == Data("unchanged bytes\n".utf8))
    }

    @Test func trackedLeafDoesNotReadAStagedDescendantWhenItBecomesAFolder() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        let path = ":[*]"
        try repo.write(path, "original leaf\n")
        try await repo.commitAll("base")
        try FileManager.default.removeItem(at: repo.root.appendingPathComponent(path))
        try repo.write(path + "/child", "new nested content\n")
        try await repo.git(["add", "-A"])
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        let file = try #require(files.first { $0.path == path && $0.staged == .deleted })
        // The missing child's blob makes any accidental descendant read observable, even
        // if the backend later discards its section before returning the selected patch.
        try await removeBlobAndWorktreeCopy(path + "/child", in: repo)
        let patch = try await backend.workingCopyReviewDiff(at: repo.root, file: file, staged: true)
        #expect(patch.map(\.kind) == [.deleted])
        #expect(patch.first?.hunks.first?.lines.map(\.text) == ["original leaf"])
    }

    @Test func symlinkToDirectoryShowsOnlyItsTargetName() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        try repo.write("target/null", "descendant contents\n")
        let target = repo.root.appendingPathComponent("target").path
        try FileManager.default.createSymbolicLink(atPath: repo.root.appendingPathComponent("link").path,
                                                    withDestinationPath: target)
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        let file = try #require(files.first { $0.path == "link" })
        let diff = try await backend.workingCopyReviewDiff(at: repo.root, file: file, staged: false)
        #expect(diff.first?.hunks.first?.lines.filter { $0.kind == .added }.map(\.text) == [target])
    }

    @Test func exactLeafScopeKeepsBothEndsWhenARenameNestsUnderTheOldName() async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        try repo.write("旧", "old content\n")
        try await repo.commitAll("base")
        try await repo.git(["mv", "旧", "hold"])
        try repo.write("旧/sibling", "other content\n")
        try await repo.git(["mv", "hold", "旧/é"])
        try repo.write("\\旧", "unrelated alias\n")
        try await repo.git(["add", "-A"])
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        let file = try #require(files.first { $0.path == "旧/é" })
        try await removeBlobAndWorktreeCopy("\\旧", in: repo)
        let patch = try await backend.workingCopyReviewDiff(at: repo.root, file: file, staged: true)
        #expect(patch.map(\.kind) == [.renamed])
        #expect(patch.first?.oldPath == "旧")
        #expect(patch.first?.newPath == "旧/é")
    }

    @Test(arguments: ["plain", "plai\\n"])
    func exactLeafScopeDoesNotReadTheLiteralSpellingOfAGlob(selected: String) async throws {
        let repo = try await TestRepo.makeEmpty()
        defer { repo.cleanUp() }
        let alias = "plai" + String(repeating: "\\", count: selected == "plain" ? 1 : 3) + "n"
        try repo.write(selected, "selected content\n")
        try repo.write(alias, "unrelated sibling\n")
        try await repo.git(["add", "-A"])
        let files = try await backend.workingCopyReviewFiles(at: repo.root)
        let file = try #require(files.first { $0.path == selected })
        try await removeBlobAndWorktreeCopy(alias, in: repo)
        let patch = try await backend.workingCopyReviewDiff(at: repo.root, file: file, staged: true)
        #expect(patch.first?.hunks.first?.lines.map(\.text) == ["selected content"])
    }

    private func removeBlobAndWorktreeCopy(_ path: String, in repo: TestRepo) async throws {
        let blob = try await repo.revParse(":" + path)
        let object = ".git/objects/" + blob.prefix(2) + "/" + blob.dropFirst(2)
        try FileManager.default.removeItem(at: repo.root.appendingPathComponent(String(object)))
        try FileManager.default.removeItem(at: repo.root.appendingPathComponent(path))
    }
}
