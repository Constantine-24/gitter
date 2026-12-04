import Foundation
import GitCore
import Testing
@testable import Gitter

struct HostedReviewInlineFeedbackTests {
    private let revision = HostedRevision(base: "base", head: "head", start: "start")

    @Test func sameRowKeepsDistinctThreadsAndProviderNoteOrder() throws {
        let file = renamedFile()
        let context = anchor("old.swift", "new.swift", old: 1, new: 1)
        let insertion = anchor("old.swift", "new.swift", old: nil, new: 2)
        let feedback = try index(files: [file], notes: [
            note("root-a", thread: "a", at: context),
            note("root-b", thread: "b", at: context),
            note("reply-2", thread: "a", at: insertion),
            note("reply-1", thread: "a", at: context),
            note("root-c", thread: "c", at: insertion)
        ], drafts: [draft("next", at: insertion)])

        let path = Data("new.swift".utf8)
        let first = try #require(feedback.files[path]?.rows[0])
        #expect(first.threads.map(\.id) == ["a", "b"])
        #expect(first.threads.map { $0.notes.map(\.id) } == [["root-a", "reply-2", "reply-1"], ["root-b"]])
        #expect(first.count == 2)
        let insertionRow = try #require(feedback.files[path]?.rows[2])
        #expect(insertionRow.threads.map(\.id) == ["c"])
        #expect(insertionRow.drafts.map(\.id) == ["next"])
        #expect(insertionRow.count == 2)
        #expect(feedback.files[path]?.count == 4)
        #expect(feedback.requestThreads.isEmpty)
        #expect(feedback.unavailableThreads.isEmpty)
    }

    @Test func matchesBothRenamePathsAndExactCoordinates() throws {
        let file = renamedFile(old: "caf\u{E9}.swift", new: "new\u{E9}.swift")
        let feedback = try index(files: [file], notes: [
            note("removed", at: anchor("caf\u{E9}.swift", "new\u{E9}.swift", old: 2, new: nil)),
            note("added", at: anchor("caf\u{E9}.swift", "new\u{E9}.swift", old: nil, new: 2)),
            note("different old bytes", at: anchor("cafe\u{301}.swift", "new\u{E9}.swift", old: 2, new: nil)),
            note("different new bytes", at: anchor("caf\u{E9}.swift", "newe\u{301}.swift", old: 2, new: nil)),
            note("both changed sides", at: anchor("caf\u{E9}.swift", "new\u{E9}.swift", old: 2, new: 2)),
            note("incomplete context", at: anchor("caf\u{E9}.swift", "new\u{E9}.swift", old: nil, new: 1))
        ])

        let path = Data("new\u{E9}.swift".utf8)
        #expect(feedback.files[path]?.rows[1]?.threads.map(\.id) == ["removed"])
        #expect(feedback.files[path]?.rows[2]?.threads.map(\.id) == ["added"])
        #expect(feedback.unavailableThreads.map(\.id) == [
            "different old bytes", "different new bytes", "both changed sides", "incomplete context"
        ])
    }

    @Test func readOnlyResolutionMetadataCountsEachCurrentUnresolvedOrUnknownThreadOnce() throws {
        let file = renamedFile()
        let location = anchor("old.swift", "new.swift", old: 1, new: 1)
        let project = HostedProject(provider: .gitLab, baseURL: URL(string: "https://example.test")!, path: "review/app")
        let actions = [
            "resolved": HostedThreadActions(target: .init(project: project, number: 1,
                id: .gitLab(discussionID: "resolved", rootNoteID: 1)), resolution: .init(gitHubThreadID: nil,
                    isResolved: true, canResolve: false, canReopen: false)),
            "unresolved": HostedThreadActions(target: .init(project: project, number: 1,
                id: .gitLab(discussionID: "unresolved", rootNoteID: 2)), resolution: .init(gitHubThreadID: nil,
                    isResolved: false, canResolve: false, canReopen: false))
        ]
        let feedback = try index(files: [file], notes: [
            note("resolved", at: location),
            note("unresolved", at: location),
            note("reply", thread: "unresolved", at: location),
            note("unknown", at: location),
            note("unavailable", at: anchor("other.swift", "other.swift", old: 1, new: 1))
        ], drafts: [draft("draft", at: location)], actions: actions)
        let contents = try #require(feedback.files[Data("new.swift".utf8)])
        #expect(contents.cues.unresolved == 1)
        #expect(contents.cues.unknown == 1)
        #expect(contents.cues.drafts == 1)
        #expect(contents.rows[0]?.threads.map(\.id) == ["resolved", "unresolved", "unknown"])
    }

    @Test func matchesProviderPathsForAddedAndDeletedFiles() throws {
        let files = [
            HostedFile(oldPath: nil, newPath: "added", kind: .added, patch: "@@ -0,0 +1 @@\n+added\n"),
            HostedFile(oldPath: "removed", newPath: nil, kind: .deleted, patch: "@@ -1 +0,0 @@\n-removed\n")
        ]
        let github = try index(provider: .gitHub, files: files, notes: [
            note("added", at: anchor(nil, "added", old: nil, new: 1)),
            note("removed", at: anchor("removed", nil, old: 1, new: nil)),
            note("wrong path", at: anchor("added", "added", old: nil, new: 1))
        ])
        let gitlab = try index(files: files, notes: [
            note("added", at: anchor("added", "added", old: nil, new: 1)),
            note("removed", at: anchor("removed", "removed", old: 1, new: nil))
        ])

        for feedback in [github, gitlab] {
            #expect(feedback.files[Data("added".utf8)]?.rows[0]?.threads.map(\.id) == ["added"])
            #expect(feedback.files[Data("removed".utf8)]?.rows[0]?.threads.map(\.id) == ["removed"])
        }
        #expect(github.unavailableThreads.map(\.id) == ["wrong path"])
        #expect(gitlab.unavailableThreads.isEmpty)
    }

    @Test func incompleteGitLabFilePathsCannotResolveOnModifiedFiles() throws {
        let file = HostedFile(oldPath: "current", newPath: "current", kind: .modified, patch: "@@ -1 +1 @@\n-old\n+new\n")
        let feedback = try index(files: [file], notes: [
            note("partial path", at: anchor(nil, "current", old: nil, new: 1))
        ])
        #expect(feedback.files.isEmpty)
        #expect(feedback.unavailableThreads.map(\.id) == ["partial path"])
    }

    @Test func preservesRequestWideAndUnavailableFeedbackWithoutInlineDuplicates() throws {
        let file = renamedFile()
        let current = anchor("old.swift", "new.swift", old: nil, new: 2)
        let noLine = anchor("old.swift", "new.swift", old: nil, new: nil)
        let late = anchor("old.swift", "new.swift", old: 100, new: nil)
        let omitted = HostedFile(oldPath: "omitted.swift", newPath: "omitted.swift", kind: .modified, patch: nil)
        let older = HostedRevision(base: revision.base, head: "earlier", start: revision.start)
        let feedback = try index(files: [file, omitted], notes: [
            note("request", at: nil, hasDiffLocation: false),
            note("older request summary", at: nil, revision: older, outdated: true, hasDiffLocation: false),
            note("older", at: current, revision: older),
            note("outdated", at: current, outdated: true),
            note("no newline marker", at: noLine),
            note("missing row", at: late),
            note("omitted", at: anchor("omitted.swift", "omitted.swift", old: 1, new: nil)),
            note("diff location missing", at: nil, hasDiffLocation: true)
        ], drafts: [
            draft("request draft", at: nil),
            draft("old draft", at: current, revision: older),
            draft("inline", at: current),
            draft("browser only", at: nil, requiresBrowser: true)
        ])
        #expect(feedback.requestThreads.map(\.id) == ["request", "older request summary"])
        #expect(feedback.unavailableThreads.map(\.id) == [
            "older", "outdated", "no newline marker", "missing row", "omitted", "diff location missing"
        ])
        #expect(feedback.requestDrafts.map(\.id) == ["request draft"])
        #expect(feedback.unavailableDrafts.map(\.id) == ["old draft", "browser only"])
        #expect(feedback.files[Data("new.swift".utf8)]?.rows[2]?.drafts.map(\.id) == ["inline"])
        #expect(feedback.files[Data("new.swift".utf8)]?.count == 1)
    }

    @Test func ambiguousFilesKeepFeedbackReachableOffDiff() throws {
        let duplicate = renamedFile()
        let feedback = try index(files: [duplicate, duplicate], notes: [
            note("ambiguous", at: anchor("old.swift", "new.swift", old: nil, new: 2))
        ])
        #expect(feedback.files.isEmpty)
        #expect(feedback.unavailableThreads.map(\.id) == ["ambiguous"])
    }

    @Test func rowIdentitySurvivesRefreshAndDoesNotFollowMovedDraft() throws {
        let file = renamedFile()
        let deletion = anchor("old.swift", "new.swift", old: 2, new: nil)
        let insertion = anchor("old.swift", "new.swift", old: nil, new: 2)
        let notes = [note("thread", at: deletion)]
        let before = try index(files: [file], notes: notes, drafts: [draft("saved", at: deletion)])
        let after = try index(files: [file], notes: notes, drafts: [draft("saved", at: insertion)])
        let path = Data("new.swift".utf8)
        let formerRow = try #require(before.files[path]?.rows[1])
        let sameRow = try #require(after.files[path]?.rows[1])
        let nextRow = try #require(after.files[path]?.rows[2])
        #expect(formerRow.id == sameRow.id)
        #expect(sameRow.id != nextRow.id)
        #expect(sameRow.drafts.isEmpty)
        #expect(nextRow.drafts.map(\.id) == ["saved"])
    }

    @Test func aBookmarkResolvesByCoordinatesEvenWhenItsParseIndexChanges() throws {
        let project = HostedProject(provider: .gitLab, baseURL: URL(string: "https://example.test")!, path: "review/app")
        let scope = HostedDraftScope(project: project, accountID: "original", number: 12)
        let original = HostedReviewDiffIdentity(scope: scope, revision: revision,
            oldPath: Data("caf\u{E9}".utf8), newPath: Data("renamed".utf8))
        let earlier = DiffLine(id: 1, kind: .context, oldNumber: 8, newNumber: 9, text: "same")
        let reparsed = DiffLine(id: 3, kind: .context, oldNumber: 8, newNumber: 9, text: "same")
        let row = try #require(HostedReviewDiffRow(file: original, line: earlier))
        let file = diff([reparsed])
        #expect(row.resolve(in: file, file: original) == reparsed)
        #expect(row.resolve(in: diff([]), file: original) == nil)
        let duplicate = DiffLine(id: 45, kind: .context, oldNumber: 8, newNumber: 9, text: "same")
        #expect(row.resolve(in: diff([reparsed, duplicate]), file: original) == nil)
    }

    @Test func aBookmarkCannotCrossScopeRevisionOrEitherRawPath() throws {
        let project = HostedProject(provider: .gitLab, baseURL: URL(string: "https://example.test")!, path: "review/app")
        let anotherProject = HostedProject(provider: .gitLab, baseURL: project.baseURL, path: "other/app")
        let scope = HostedDraftScope(project: project, accountID: "original", number: 12)
        let oldPath = Data("caf\u{E9}".utf8)
        let newPath = Data("renam\u{E9}d".utf8)
        let original = HostedReviewDiffIdentity(scope: scope, revision: revision, oldPath: oldPath, newPath: newPath)
        let line = DiffLine(id: 1, kind: .removed, oldNumber: 8, newNumber: nil, text: "same")
        let row = try #require(HostedReviewDiffRow(file: original, line: line))
        let file = diff([line])
        let rejected = [
            HostedReviewDiffIdentity(scope: .init(project: anotherProject, accountID: "original", number: 12),
                revision: revision, oldPath: oldPath, newPath: newPath),
            HostedReviewDiffIdentity(scope: .init(project: project, accountID: "different", number: 12),
                revision: revision, oldPath: oldPath, newPath: newPath),
            HostedReviewDiffIdentity(scope: .init(project: project, accountID: "original", number: 13),
                revision: revision, oldPath: oldPath, newPath: newPath),
            HostedReviewDiffIdentity(scope: scope, revision: .init(base: "other", head: "head", start: "start"),
                oldPath: oldPath, newPath: newPath),
            HostedReviewDiffIdentity(scope: scope, revision: .init(base: "base", head: "other", start: "start"),
                oldPath: oldPath, newPath: newPath),
            HostedReviewDiffIdentity(scope: scope, revision: .init(base: "base", head: "head", start: "other"),
                oldPath: oldPath, newPath: newPath),
            HostedReviewDiffIdentity(scope: scope, revision: revision,
                oldPath: Data("cafe\u{301}".utf8), newPath: newPath),
            HostedReviewDiffIdentity(scope: scope, revision: revision,
                oldPath: oldPath, newPath: Data("rename\u{301}d".utf8))
        ]
        #expect(row.resolve(in: file, file: original) == line)
        for identity in rejected {
            #expect(row.resolve(in: file, file: identity) == nil)
        }
    }

    private func diff(_ lines: [DiffLine]) -> FileDiff {
        FileDiff(oldPath: "original", newPath: "renamed", kind: .renamed, isBinary: false, hunks: [
            Hunk(header: "@@", oldStart: 8, oldCount: 1, newStart: 9, newCount: 1, lines: lines)
        ])
    }

    private func renamedFile(old: String = "old.swift", new: String = "new.swift") -> HostedFile {
        HostedFile(oldPath: old, newPath: new, kind: .renamed,
            patch: "@@ -1,2 +1,2 @@\n context\n-deleted\n+inserted\n\\ No newline at end of file\n")
    }

    private func index(provider: HostedProvider = .gitLab, files: [HostedFile],
                       notes: [HostedDiscussion], drafts: [HostedDraft] = [],
                       actions: [String: HostedThreadActions] = [:]) throws -> HostedReviewInlineFeedback {
        let request = HostedRequest(number: 1, title: "Change", author: "author", sourceBranch: "source",
            targetBranch: "target", isDraft: false, isOpen: true,
            webURL: try #require(URL(string: "https://example.test/changes/1")))
        let snapshot = HostedReviewSnapshot(request: request, revision: revision, files: files, discussions: notes,
            verdicts: [.comment], filesIncomplete: false, threadActions: actions)
        return HostedReviewInlineFeedback(snapshot: snapshot, drafts: drafts, provider: provider)
    }

    private func anchor(_ oldPath: String?, _ newPath: String?, old: Int?, new: Int?) -> HostedLineAnchor {
        HostedLineAnchor(oldPath: oldPath, newPath: newPath, oldLine: old, newLine: new)
    }

    private func note(_ id: String, thread: String? = nil, at anchor: HostedLineAnchor?,
                      revision: HostedRevision? = nil, outdated: Bool = false, hasDiffLocation: Bool? = nil) -> HostedDiscussion {
        HostedDiscussion(id: id, author: "reviewer", body: id, anchor: anchor, revision: revision ?? self.revision,
            isOutdated: outdated, threadID: thread, hasDiffLocation: hasDiffLocation)
    }

    private func draft(_ id: String, at anchor: HostedLineAnchor?, revision: HostedRevision? = nil,
                       requiresBrowser: Bool? = nil) -> HostedDraft {
        HostedDraft(id: id, body: id, anchor: anchor, revision: revision ?? self.revision, requiresBrowser: requiresBrowser)
    }
}
