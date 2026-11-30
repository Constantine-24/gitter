import Foundation
import Testing
@testable import Gitter

@Suite struct GitLabReviewClientTests {
    @Test func rejectsANumericProjectIDBeforeSending() async {
        let fixture = GitLabFixture([])
        let project = HostedProject(provider: .gitLab, baseURL: Self.project.baseURL, path: "14")
        await #expect(throws: HostedReviewError.invalidEndpoint) {
            try await fixture.client.openRequests(in: project)
        }
    }

    @Test func missingPublishedDraftPreventsApprovalEvenWhenServerRemovedTheDraft() async throws {
        let fixture = GitLabFixture(Self.preflight(serverDrafts: Self.draftJSON.array) + [
            response(.publish, status: 204), response(.drafts, "[]"),
            response(.discussions, "[]"), response(.request, Self.requestJSON),
            response(.approve, #"{"user_has_approved":true}"#)
        ])
        let result = try await Self.submit(fixture, drafts: [Self.draft], verdict: .approve)
        #expect(!result.feedbackPublished)
        #expect(!result.verdictApplied)
        #expect(result.requiresReconciliation)
        #expect(await fixture.mutations().map(\.endpoint) == [.publish])
    }

    @Test func unexpectedPublishedFeedbackPreventsApproval() async throws {
        let fixture = GitLabFixture(Self.preflight() + [
            response(.publish, status: 204),
            Self.discussion([
                Self.publishedNote(id: 55, body: "Confirmed summary"),
                Self.publishedNote(id: 56, body: "Added in a browser")
            ]),
            response(.request, Self.requestJSON), response(.approve, #"{"user_has_approved":true}"#)
        ])
        let result = try await Self.submit(fixture, summary: "Confirmed summary", verdict: .approve)
        #expect(result.feedbackPublished)
        #expect(!result.verdictApplied)
        #expect(result.requiresReconciliation)
        #expect(await fixture.mutations().map(\.endpoint) == [.publish])
    }

    @Test func verdictOnlyPublicationChecksForUnexpectedNewNotes() async throws {
        let fixture = GitLabFixture(Self.preflight() + [
            response(.publish, status: 204),
            Self.discussion([Self.publishedNote(id: 56, body: "Added in a browser")]),
            response(.reviewers, """
                [{"user":{"id":12,"username":"reviewer"},"state":"requested_changes"}]
                """),
            response(.request, Self.requestJSON)
        ])
        let result = try await Self.submit(fixture, verdict: .requestChanges)
        #expect(!result.feedbackPublished)
        #expect(result.verdictApplied)
        #expect(result.requiresReconciliation)
        #expect(await fixture.requests(.discussions).count == 2)
        #expect(await fixture.mutations().map(\.endpoint) == [.publish])
    }

    @Test func refusesLateDraftBeforeVerdictOnlyPublication() async throws {
        let fixture = GitLabFixture(Self.preflight(serverDrafts: Self.draftJSON.array))
        await #expect(throws: HostedReviewError.draftsChanged) {
            try await Self.submit(fixture, verdict: .requestChanges)
        }
        #expect(await fixture.mutations().isEmpty)
    }

    @Test func doesNotCountOldNotesOrNotesFromAnotherAccountTowardMissingDuplicates() async throws {
        let secondDraft = HostedDraft(id: "9", body: Self.draft.body, anchor: Self.anchor, revision: Self.revision)
        let serverDrafts = "[\(Self.draftJSON),\(Self.draftJSON.replacingOccurrences(of: "\"id\":8", with: "\"id\":9"))]"
        let previous = Self.publishedNote(id: 99, body: Self.draft.body, inline: true)
        let expected = Self.publishedNote(id: 100, body: Self.draft.body, inline: true)
        let bystander = Self.publishedNote(id: 101, body: Self.draft.body, inline: true, authorID: 13)
        let summary = Self.publishedNote(id: 102, body: "Summary")
        let fixture = GitLabFixture(Self.preflight(serverDrafts: serverDrafts, previousNotes: [previous]) + [
            response(.publish, status: 204), response(.drafts, "[]"),
            Self.discussion([previous, expected, bystander, summary]), response(.request, Self.requestJSON),
            response(.approve, #"{"user_has_approved":true}"#)
        ])
        let result = try await Self.submit(fixture, drafts: [Self.draft, secondDraft], summary: "Summary", verdict: .approve)
        #expect(result.feedbackPublished)
        #expect(!result.verdictApplied)
        #expect(result.requiresReconciliation)
        #expect(await fixture.mutations().map(\.endpoint) == [.publish])
    }

    @Test func listsAndLoadsPaginatedFilesAndDiscussions() async throws {
        let fixture = GitLabFixture([
            response(.requests, Self.requestJSON.array, next: "2"),
            response(.requests, Self.requestJSON.array),
            response(.request, Self.requestJSON),
            response(.diffs, Self.diffJSON.array, next: "2"),
            response(.diffs, """
                [{"old_path":"large","new_path":"large","diff":"","too_large":true}]
                """),
            response(.discussions, """
                [{"notes":[{"id":45,"author":{"username":"peer"},"body":"Look here","position":\(Self.positionJSON)}]}]
                """, next: "2"),
            response(.discussions, """
                [{"notes":[{"id":46,"author":{"username":"author"},"body":"General feedback"}]}]
                """),
            response(.metadata, Self.currentVersion),
            response(.approvals, Self.canApprove),
            response(.request, Self.requestJSON)
        ])
        let client = fixture.client
        let requests = try await client.openRequests(in: Self.project)
        #expect(requests.map(\.number) == [4])
        let snapshot = try await client.snapshot(in: Self.project, number: 4)
        #expect(snapshot.revision == Self.revision)
        #expect(snapshot.verdicts == [.comment, .approve, .requestChanges])
        #expect(snapshot.supportsSummary)
        #expect(snapshot.files.map(\.displayPath) == ["new.txt", "large"])
        #expect(snapshot.files[0].parsedDiff != nil)
        #expect(snapshot.files[1].parsedDiff == nil)
        #expect(snapshot.filesIncomplete)
        #expect(snapshot.discussions.first?.anchor == Self.anchor)
        #expect(snapshot.discussions.first?.isOutdated == false)
        #expect(snapshot.discussions.last?.body == "General feedback")
        let firstSecondPage = await fixture.requests(.requests).last
        #expect(firstSecondPage?.query.contains(URLQueryItem(name: "page", value: "2")) == true)
        #expect(firstSecondPage?.query.contains(URLQueryItem(name: "state", value: "opened")) == true)
    }

    @Test func onlyActualDiscussionsCarryActionsAndResolutionMustBeExplicit() async throws {
        let root = Self.publishedNote(id: 45, body: "A thread", inline: true)
            .replacingOccurrences(of: #""system":false"#, with: #""system":false,"resolvable":true,"resolved":false"#)
        let fixture = GitLabFixture([
            response(.request, Self.requestJSON), response(.diffs, Self.diffJSON.array),
            response(.discussions, """
                [{"id":"thread","individual_note":false,"notes":[\(root)]},
                 {"id":"individual","individual_note":true,"notes":[\(Self.publishedNote(id: 46, body: "Individual"))]},
                 {"individual_note":false,"notes":[\(Self.publishedNote(id: 47, body: "Synthetic ID"))]},
                 {"id":"unknown","notes":[\(Self.publishedNote(id: 48, body: "Unknown type"))]},
                 {"id":"unresolved","individual_note":false,"notes":[\(Self.publishedNote(id: 49, body: "No resolution state"))]},
                 {"id":"system","individual_note":false,"notes":[
                     {"id":50,"body":"System","system":true,"author":{"username":"bot"}},
                     \(Self.publishedNote(id: 51, body: "Reply after system"))
                 ]},
                 {"id":"duplicate","individual_note":false,"notes":[\(Self.publishedNote(id: 52, body: "Duplicate ID"))]},
                 {"id":"duplicate","individual_note":false,"notes":[]}]
                """),
            response(.metadata, Self.currentVersion), response(.approvals, Self.canApprove),
            response(.request, Self.requestJSON)
        ])

        let snapshot = try await fixture.client.snapshot(in: Self.project, number: 4)

        #expect(Set(snapshot.threadActions.keys) == ["thread", "unresolved"])
        let actions = try #require(snapshot.threadActions["thread"])
        #expect(actions.target == HostedThreadTarget(project: Self.project, number: 4,
                                                     id: .gitLab(discussionID: "thread", rootNoteID: 45)))
        #expect(actions.resolution == .init(gitHubThreadID: nil, isResolved: false, canResolve: true, canReopen: false,
                                            gitLabResolvableNoteIDs: [45]))
        #expect(snapshot.threadActions["unresolved"]?.resolution == nil)
        #expect(snapshot.discussions.map(\.id) == ["45", "46", "47", "48", "49", "51", "52"])
    }

    @Test func postsExactlyOneDiscussionNoteAndRefusesQuickActions() async throws {
        let actions = HostedThreadActions(
            target: .init(project: Self.project, number: 4, id: .gitLab(discussionID: "thread", rootNoteID: 45)), resolution: nil)
        let fixture = GitLabFixture([
            response(.threadReply, Self.publishedNote(id: 46, body: "A **reply**"), status: 201)
        ])
        await #expect(throws: HostedReviewError.unsupported) {
            try await fixture.client.mutateThread(.reply("Thanks!\n> /close"), on: actions, accountID: "12")
        }
        #expect(await fixture.mutations().isEmpty)
        try await fixture.client.mutateThread(.reply("A **reply**"), on: actions, accountID: "12")
        let writes = await fixture.mutations()
        #expect(writes.map(\.endpoint) == [.threadReply])
        #expect(writes.map(\.method) == ["POST"])
        let body = try #require(writes.first).decodedBody
        #expect(body["body"] as? String == "A **reply**")
        #expect(body.count == 1)
    }

    @Test(arguments: [false, true]) func explicitlySetsAndVerifiesGitLabDiscussionResolution(desired: Bool) async throws {
        let actions = HostedThreadActions(
            target: .init(project: Self.project, number: 4, id: .gitLab(discussionID: "thread", rootNoteID: 45)),
            resolution: .init(gitHubThreadID: nil, isResolved: !desired, canResolve: desired, canReopen: !desired,
                              gitLabResolvableNoteIDs: [45]))
        func returnedDiscussion(_ resolved: Bool) -> String {
            let root = Self.publishedNote(id: 45, body: "A discussion")
                .replacingOccurrences(of: #""system":false"#, with: #""system":false,"resolvable":true,"resolved":\#(resolved)"#)
            return #"{"id":"thread","individual_note":false,"notes":[\#(root)]}"#
        }
        let fixture = GitLabFixture([
            response(.thread, returnedDiscussion(desired)),
            response(.thread, returnedDiscussion(!desired)),
        ])

        try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "12")
        await #expect(throws: HostedReviewError.ambiguous) {
            try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "12")
        }
        let writes = await fixture.mutations()
        #expect(writes.map(\.method) == ["PUT", "PUT"])
        let body = try #require(writes.first).decodedBody
        #expect(body["resolved"] as? Bool == desired)
        #expect(body.count == 1)
    }

    @Test(arguments: ["legacy", "current", "inconsistent", "unknown"])
    func derivesGitLabDiscussionStateFromAllResolvableNotes(mode: String) async throws {
        let root = Self.resolvableNote(id: 45, resolved: true)
        let reply = Self.resolvableNote(id: 46, resolved: mode == "unknown" ? nil : false)
        let individual = Self.publishedNote(id: 47, body: "Non-resolvable note")
            .replacingOccurrences(of: #""system":false"#, with: #""system":false,"resolvable":false"#)
        let system = Self.publishedNote(id: 48, body: "System note")
            .replacingOccurrences(of: #""system":false"#, with: #""system":true"#)
        let metadata = switch mode {
        case "current": #","resolvable":true,"resolved":false"#
        case "inconsistent": #","resolvable":true,"resolved":true"#
        default: ""
        }
        let fixture = GitLabFixture([
            response(.request, Self.requestJSON), response(.diffs, Self.diffJSON.array),
            response(.discussions, #"{"id":"thread","individual_note":false,"notes":[\#(root),\#(reply),\#(individual),\#(system)]\#(metadata)}"#.array),
            response(.metadata, Self.currentVersion), response(.approvals, Self.canApprove),
            response(.request, Self.requestJSON)
        ])

        let actions = try #require(try await fixture.client.snapshot(in: Self.project, number: 4).threadActions["thread"])
        if mode == "legacy" || mode == "current" {
            #expect(actions.resolution?.isResolved == false)
            #expect(actions.canSetResolved(true))
            #expect(!actions.canSetResolved(false))
            #expect(actions.resolution?.gitLabResolvableNoteIDs == [45, 46])
        } else {
            #expect(actions.resolution == nil)
        }
    }

    @Test(arguments: [false, true]) func refusesPartialGitLabResolutionEvenWhenRootMatches(desired: Bool) async throws {
        let actions = HostedThreadActions(
            target: .init(project: Self.project, number: 4, id: .gitLab(discussionID: "thread", rootNoteID: 45)),
            resolution: .init(gitHubThreadID: nil, isResolved: !desired, canResolve: desired, canReopen: !desired,
                              gitLabResolvableNoteIDs: [45, 46]))
        let root = Self.resolvableNote(id: 45, resolved: desired)
        let partial = Self.resolvableNote(id: 46, resolved: !desired)
        let complete = Self.resolvableNote(id: 46, resolved: desired)
        let fixture = GitLabFixture([
            response(.thread, #"{"id":"thread","individual_note":false,"notes":[\#(root)],"resolvable":true,"resolved":\#(desired)}"#),
            response(.thread, #"{"id":"thread","individual_note":false,"notes":[\#(root),\#(partial)]}"#),
            response(.thread, #"{"id":"thread","individual_note":false,"notes":[\#(root),\#(complete)],"resolved":\#(!desired)}"#),
            response(.thread, #"{"id":"thread","individual_note":false,"notes":[\#(root),\#(complete)],"resolved":\#(desired)}"#),
        ])

        await #expect(throws: HostedReviewError.ambiguous) {
            try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "12")
        }
        await #expect(throws: HostedReviewError.ambiguous) {
            try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "12")
        }
        await #expect(throws: HostedReviewError.ambiguous) {
            try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "12")
        }
        try await fixture.client.mutateThread(.setResolved(desired), on: actions, accountID: "12")
        #expect(await fixture.mutations().map(\.method) == ["PUT", "PUT", "PUT", "PUT"])
    }

    @Test func rejectsSnapshotWhenTargetRevisionChangesWithSameHead() async throws {
        let moved = Self.requestJSON.replacingOccurrences(of: Self.start, with: String(repeating: "d", count: 40))
        let fixture = GitLabFixture([
            response(.request, Self.requestJSON), response(.diffs, "[]"), response(.discussions, "[]"),
            response(.metadata, Self.oldVersion), response(.approvals, "{}"), response(.request, moved)
        ])

        await #expect(throws: HostedReviewError.revisionChanged) {
            try await fixture.client.snapshot(in: Self.project, number: 4)
        }
    }

    @Test func loadsReplyLocationsFromTheDiscussionRoot() async throws {
        let oldPosition = Self.positionJSON.replacingOccurrences(of: Self.head, with: String(repeating: "d", count: 40))
        let fixture = GitLabFixture([
            response(.request, Self.requestJSON),
            response(.diffs, Self.diffJSON.array),
            response(.discussions, """
                [{"id":"one","notes":[
                    {"id":45,"author":{"username":"peer"},"body":"Look here","position":\(Self.positionJSON)},
                    {"id":46,"author":{"username":"author"},"body":"First reply"},
                    {"id":48,"author":{"username":"peer"},"body":"Later reply","position":\(oldPosition)}
                ]}]
                """, next: "2"),
            response(.discussions, """
                [{"id":"two","notes":[
                    {"id":47,"author":{"username":"other"},"body":"Separate thread","position":\(Self.positionJSON)}
                ]}]
                """),
            response(.metadata, Self.currentVersion),
            response(.approvals, Self.canApprove),
            response(.request, Self.requestJSON)
        ])

        let notes = try await fixture.client.snapshot(in: Self.project, number: 4).discussions

        #expect(notes.map(\.id) == ["45", "46", "48", "47"])
        #expect(notes.map(\.threadID) == ["one", "one", "one", "two"])
        #expect(notes.allSatisfy { $0.anchor == Self.anchor && $0.revision == Self.revision && !$0.isOutdated })
    }

    @Test func retainsThreadsWithUnavailableDiffLocations() async throws {
        let olderHead = String(repeating: "d", count: 40)
        let olderPosition = Self.positionJSON.replacingOccurrences(of: Self.head, with: olderHead)
        let filePosition = Self.positionJSON.replacingOccurrences(of: #","new_line":1"#, with: "")
            .replacingOccurrences(of: #""text""#, with: #""file""#)
        let fixture = GitLabFixture([
            response(.request, Self.requestJSON),
            response(.diffs, Self.diffJSON.array),
            response(.discussions, """
                [
                    {"id":"previous","notes":[
                        {"id":45,"author":{"username":"peer"},"body":"Previous revision","position":\(olderPosition)},
                        {"id":46,"author":{"username":"author"},"body":"Reply to older note","position":\(Self.positionJSON)}
                    ]},
                    {"id":"file","notes":[
                        {"id":47,"author":{"username":"peer"},"body":"Whole file","position":\(filePosition)},
                        {"id":48,"author":{"username":"peer"},"body":"Reply to file note"}
                    ]},
                    {"id":"missing","notes":[
                        {"id":49,"author":{"username":"peer"},"body":"Missing location","type":"DiffNote"}
                    ]},
                    {"id":"general","notes":[
                        {"id":50,"author":{"username":"peer"},"body":"Whole request","position":{}}
                    ]}
                ]
                """),
            response(.metadata, Self.currentVersion),
            response(.approvals, Self.canApprove),
            response(.request, Self.requestJSON)
        ])

        let notes = try await fixture.client.snapshot(in: Self.project, number: 4).discussions

        let olderRevision = HostedRevision(base: Self.base, head: olderHead, start: Self.start)
        #expect(notes.map(\.id) == ["45", "46", "47", "48", "49", "50"])
        #expect(notes.map(\.threadID) == ["previous", "previous", "file", "file", "missing", "general"])
        #expect(notes.map(\.hasDiffLocation) == [true, true, true, true, true, false])
        #expect(notes.map(\.revision) == [olderRevision, olderRevision, Self.revision, Self.revision, nil, nil])
        #expect(notes.map(\.anchor) == [Self.anchor, Self.anchor, nil, nil, nil, nil])
        #expect(notes.map(\.isOutdated) == [true, true, false, false, false, false])
    }

    @Test func publishesModernCommentWithoutChangingReviewerState() async throws {
        let markdown = "**Summary** with *context* and `check(cafe\u{0301})`."
        let fixture = GitLabFixture(Self.preflight(serverDrafts: Self.draftJSON.array) + [
            Self.discussion([
                Self.publishedNote(id: 55, body: markdown),
                Self.publishedNote(id: 56, body: Self.draft.body, inline: true)
            ]),
            response(.publish, status: 204), response(.drafts, "[]")
        ])

        let summary = markdown + "\r\n "
        let result = try await Self.submit(fixture, drafts: [Self.draft], summary: summary)
        #expect(result.feedbackPublished)
        #expect(result.verdictApplied)
        #expect(!result.requiresReconciliation)
        #expect(await fixture.mutations().map(\.endpoint) == [.publish])
        let body = try await Self.lastMutation(fixture).decodedBody
        let postedSummary = try #require(body["note"] as? String)
        #expect(postedSummary.utf8.elementsEqual(summary.utf8))
        #expect(body["reviewer_state"] == nil)
        #expect(await fixture.lastReadBeforePublication() == .drafts)
    }

    @Test func refusesChangedDraftTextEvenWhenIDAndAnchorMatch() async throws {
        let changedDraft = Self.draftJSON.replacingOccurrences(of: "Inline feedback", with: "Edited in a browser")
        let fixture = GitLabFixture(Self.preflight(serverDrafts: changedDraft.array))

        await #expect(throws: HostedReviewError.draftsChanged) {
            try await Self.submit(fixture, drafts: [Self.draft])
        }
        #expect(await fixture.mutations().isEmpty)
    }

    @Test func refusesQuickActionsInSummaryAndPreviouslySavedDrafts() async throws {
        for summary in ["Review\n/MeRgE", "Review\n/\rmerge"] {
            let summaryFixture = GitLabFixture(Self.preflight())
            await #expect(throws: HostedReviewError.unsupported) {
                try await Self.submit(summaryFixture, summary: summary)
            }
            #expect(await summaryFixture.mutations().isEmpty)
        }

        let command = "Review\r\n  /label ~urgent"
        let bodyJSON = String(decoding: try JSONEncoder().encode(command), as: UTF8.self)
        let serverDraft = """
            {"id":8,"note":\(bodyJSON),"position":\(Self.positionJSON)}
            """
        let draft = HostedDraft(id: "8", body: command, anchor: Self.anchor, revision: Self.revision)
        let draftFixture = GitLabFixture(Self.preflight(serverDrafts: serverDraft.array))
        await #expect(throws: HostedReviewError.unsupported) {
            try await Self.submit(draftFixture, drafts: [draft])
        }
        #expect(await draftFixture.mutations().isEmpty)
    }

    @Test func refusesDraftThatCanResolveABrowserDiscussion() async throws {
        let fixture = GitLabFixture(Self.preflight(serverDrafts: """
            [{"id":8,"note":"Inline feedback","resolve_discussion":true,"discussion_id":"thread","position":\(Self.positionJSON)}]
            """))

        await #expect(throws: HostedReviewError.unsupported) {
            try await Self.submit(fixture, drafts: [Self.draft])
        }
        #expect(await fixture.mutations().isEmpty)
    }

    @Test(arguments: ["image", "range", "reply", "resolve", "quick action"])
    func requiresBrowserForRemoteDraftFormatsAndActions(_ format: String) async throws {
        let json: String
        switch format {
        case "image":
            json = Self.draftJSON.replacingOccurrences(of: "\"text\"", with: "\"image\"")
        case "range":
            json = Self.draftJSON.replacingOccurrences(of: "\"new_line\":1", with: "\"new_line\":1,\"line_range\":{}")
        case "reply":
            json = Self.draftJSON.replacingOccurrences(of: "\"resolve_discussion\":false",
                                                       with: "\"discussion_id\":\"a-thread\"")
        case "resolve":
            json = Self.draftJSON.replacingOccurrences(of: "\"resolve_discussion\":false",
                                                       with: "\"resolve_discussion\":true")
        default:
            json = Self.draftJSON.replacingOccurrences(of: "Inline feedback", with: "Feedback\\n/close")
        }
        let fixture = GitLabFixture([
            response(.drafts, json.array),
            response(.request, Self.requestJSON), response(.request, Self.requestJSON),
            response(.diffs, Self.diffJSON.array), response(.draft, json), response(.draft, json)
        ])
        let client = fixture.client
        let drafts = try await client.pendingDrafts(in: Self.project, number: 4)
        let browserDraft = try #require(drafts.first)
        #expect(browserDraft.requiresBrowser == true)
        await #expect(throws: HostedReviewError.unsupported) {
            try await client.saveDraft(in: Self.project, number: 4, draft: Self.draft, replacing: Self.draft)
        }
        await #expect(throws: HostedReviewError.unsupported) {
            try await client.deleteDraft(in: Self.project, number: 4, draft: Self.draft)
        }
        #expect(await fixture.mutations().isEmpty)
    }

    @Test func decodesExistingDraftsWithoutBrowserOnlyMetadata() throws {
        let old = Data(#"{"id":"previous","body":"feedback"}"#.utf8)
        let draft = try JSONDecoder().decode(HostedDraft.self, from: old)
        #expect(draft == HostedDraft(id: "previous", body: "feedback", anchor: nil, revision: nil))
        #expect(draft.requiresBrowser == nil)
    }

    @Test func refusesADraftOutsideTheReviewedHunk() async throws {
        let anchor = HostedLineAnchor(oldPath: "old.txt", newPath: "new.txt", oldLine: nil, newLine: 50)
        let draft = HostedDraft(id: "8", body: "Inline feedback", anchor: anchor, revision: Self.revision)
        let moved = Self.draftJSON.replacingOccurrences(of: "\"new_line\":1", with: "\"new_line\":50")
        let fixture = GitLabFixture(Self.preflight(serverDrafts: moved.array))

        await #expect(throws: HostedReviewError.revisionChanged) {
            try await Self.submit(fixture, drafts: [draft])
        }
        #expect(await fixture.mutations().isEmpty)
    }

    @Test func usesBrowserFallbackForLegacyRequestChangesAndSummary() async throws {
        for verdict: HostedVerdict in [.comment, .requestChanges] {
            let fixture = GitLabFixture(Self.preflight(version: Self.oldVersion))
            await #expect(throws: HostedReviewError.unsupported) {
                try await Self.submit(fixture, summary: "Summary", verdict: verdict)
            }
            #expect(await fixture.mutations().isEmpty)
        }
        let fixture = GitLabFixture([
            response(.request, Self.requestJSON), response(.request, Self.requestJSON),
            response(.diffs, Self.diffJSON.array), Self.discussion([]),
            response(.metadata, Self.oldVersion), response(.approvals, Self.canApprove)
        ])
        let snapshot = try await fixture.client.snapshot(in: Self.project, number: 4)
        #expect(!snapshot.supportsSummary)
        #expect(snapshot.verdicts == [.comment, .approve])
    }

    @Test func detectsRequestChangesDowngradeAfterFeedbackPublication() async throws {
        let fixture = GitLabFixture(Self.preflight() + [
            response(.publish, status: 204),
            Self.discussion([Self.publishedNote(id: 55, body: "Please fix")]),
            response(.reviewers, """
                [{"user":{"id":12,"username":"reviewer"},"state":"reviewed"},
                 {"user":{"id":13,"username":"other"},"state":"requested_changes"}]
                """),
            response(.request, Self.requestJSON)
        ])

        let result = try await Self.submit(fixture, summary: "Please fix", verdict: .requestChanges)
        #expect(result.feedbackPublished)
        #expect(!result.verdictApplied)
        #expect(result.message != nil)
        let body = try await Self.lastMutation(fixture).decodedBody
        #expect(body["reviewer_state"] as? String == "requested_changes")
    }

    @Test func detectsDraftsLeftAfterSuccessfulBulkResponseAndSkipsApproval() async throws {
        let fixture = GitLabFixture(Self.preflight(serverDrafts: Self.draftJSON.array) + [
            response(.publish, status: 204), response(.drafts, Self.draftJSON.array), Self.discussion([])
        ])

        let result = try await Self.submit(fixture, drafts: [Self.draft], verdict: .approve)
        #expect(!result.verdictApplied)
        #expect(!result.canRetryApproval)
        #expect(result.requiresReconciliation)
        #expect(result.message != nil)
        #expect(await fixture.mutations().map(\.endpoint) == [.publish])
    }

    @Test func verifiesRequestChangesEvenWhenSomeDraftsRemain() async throws {
        let fixture = GitLabFixture(Self.preflight(serverDrafts: Self.draftJSON.array) + [
            response(.publish, status: 204), response(.drafts, Self.draftJSON.array), Self.discussion([]),
            response(.reviewers, """
                [{"user":{"id":12,"username":"reviewer"},"state":"requested_changes"}]
                """),
            response(.request, Self.requestJSON)
        ])
        let result = try await Self.submit(fixture, drafts: [Self.draft], verdict: .requestChanges)
        #expect(!result.feedbackPublished)
        #expect(result.verdictApplied)
        #expect(result.message != nil)
        #expect(await fixture.mutations().map(\.endpoint) == [.publish])
    }

    @Test func allowsApprovalOnlyRetryForDefiniteTransientRefusal() async throws {
        let fixture = GitLabFixture(Self.preflight() + [
            response(.publish, status: 204), response(.request, Self.requestJSON),
            Self.discussion([Self.publishedNote(id: 55, body: "Looks good")]),
            response(.approve, status: 429), response(.request, Self.requestJSON),
            response(.approvals, Self.canApprove)
        ])

        let result = try await Self.submit(fixture, summary: "Looks good", verdict: .approve)
        #expect(result.feedbackPublished)
        #expect(!result.verdictApplied)
        #expect(result.canRetryApproval)
        #expect(!result.requiresReconciliation)

        let retry = GitLabFixture(Self.preflight() + [response(.approve, #"{"user_has_approved":true}"#)])
        let retryResult = try await Self.submit(retry, verdict: .approve)
        #expect(!retryResult.feedbackPublished)
        #expect(retryResult.verdictApplied)
        #expect(await retry.mutations().map(\.endpoint) == [.approve])
        let retryBody = try await Self.lastMutation(retry).decodedBody
        #expect(retryBody["sha"] as? String == Self.head)
        #expect(retryBody["publish_review"] == nil)
    }

    @Test func blocksApprovalRetryOnStaleOrUncertainOutcome() async throws {
        for status in [409, 503] {
            let fixture = GitLabFixture(Self.preflight() + [
                response(.publish, status: 204), response(.request, Self.requestJSON), response(.approve, status: status),
                Self.discussion([Self.publishedNote(id: 55, body: "Looks good")])
            ])
            let result = try await Self.submit(fixture, summary: "Looks good", verdict: .approve)
            #expect(result.feedbackPublished)
            #expect(!result.verdictApplied)
            #expect(!result.canRetryApproval)
            #expect(result.requiresReconciliation == (status == 503))
            #expect(result.message != nil)
            #expect(await fixture.mutations().map(\.endpoint) == [.publish, .approve])
        }
    }

    @Test func reportsAmbiguousPublicationWithoutRepeatingMutations() async throws {
        for status in [422, 503] {
            let fixture = GitLabFixture(Self.preflight() + [response(.publish, status: status)])
            await #expect(throws: HostedReviewError.ambiguous) {
                try await Self.submit(fixture, summary: "Looks good", verdict: .approve)
            }
            #expect(await fixture.mutations().map(\.endpoint) == [.publish])
        }
    }

    @Test(arguments: ["body", "anchor path", "anchor line", "revision", "ID"])
    func refusesIndividualDraftChangesAtTheLastRead(_ field: String) async throws {
        let path = "Cafe\u{0301}.txt"
        let originalAnchor = HostedLineAnchor(oldPath: path, newPath: "new.txt", oldLine: nil, newLine: 1)
        let originalPath = Self.positionJSON.replacingOccurrences(of: "old.txt", with: path)
        let originalBody = "Cafe\u{0301}"
        let original = HostedDraft(id: "8", body: originalBody, anchor: originalAnchor, revision: Self.revision)
        let json = """
            {"id":8,"note":"\(originalBody)","position":\(originalPath)}
            """
        let changed: String
        switch field {
        case "body": changed = json.replacingOccurrences(of: "\"\(originalBody)\"", with: "\"Café\"")
        case "anchor path": changed = json.replacingOccurrences(of: path, with: "Café.txt")
        case "anchor line": changed = json.replacingOccurrences(of: "\"new_line\":1", with: "\"new_line\":2")
        case "revision": changed = json.replacingOccurrences(of: Self.base, with: String(repeating: "d", count: 40))
        default: changed = json.replacingOccurrences(of: "\"id\":8", with: "\"id\":9")
        }
        let fixture = GitLabFixture([
            response(.request, Self.requestJSON), response(.request, Self.requestJSON),
            response(.diffs, Self.diffJSON.array), response(.draft, changed), response(.draft, changed)
        ])
        let replacement = HostedDraft(id: original.id, body: "Changed locally", anchor: Self.anchor, revision: Self.revision)
        await #expect(throws: HostedReviewError.draftsChanged) {
            try await fixture.client.saveDraft(in: Self.project, number: 4, draft: replacement, replacing: original)
        }
        await #expect(throws: HostedReviewError.draftsChanged) {
            try await fixture.client.deleteDraft(in: Self.project, number: 4, draft: original)
        }
        #expect(await fixture.mutations().isEmpty)
    }

    @Test func createsUpdatesAndDeletesExplicitServerDrafts() async throws {
        let markdown = """
            Check `parse(cafe\u{0301})`.

            ````swift
                let fence = "```"

                return fence
            ````
            """
        let bodyJSON = String(decoding: try JSONEncoder().encode(markdown), as: UTF8.self)
        let draftJSON = """
            {"id":8,"note":\(bodyJSON),"resolve_discussion":false,"position":\(Self.positionJSON)}
            """
        let fixture = GitLabFixture([
            response(.request, Self.requestJSON), response(.diffs, Self.diffJSON.array),
            response(.request, Self.requestJSON), response(.drafts, draftJSON, status: 201),
            response(.request, Self.requestJSON), response(.draft, draftJSON),
            response(.diffs, Self.diffJSON.array), response(.request, Self.requestJSON),
            response(.draft, draftJSON), response(.draft, draftJSON), response(.draft, status: 204)
        ])
        let unsaved = HostedDraft(id: "", body: markdown + "\r\n ", anchor: Self.anchor, revision: Self.revision)
        let client = fixture.client
        let created = try await client.saveDraft(in: Self.project, number: 4, draft: unsaved, replacing: nil)
        #expect(created == HostedDraft(id: "8", body: markdown, anchor: Self.anchor, revision: Self.revision))
        #expect(created.body.utf8.elementsEqual(markdown.utf8))
        let updated = try await client.saveDraft(in: Self.project, number: 4, draft: created, replacing: created)
        #expect(updated == created)
        #expect(updated.body.utf8.elementsEqual(markdown.utf8))
        try await client.deleteDraft(in: Self.project, number: 4, draft: updated)

        let mutations = await fixture.mutations()
        #expect(mutations.map(\.method) == ["POST", "PUT", "DELETE"])
        let bodies = try mutations.prefix(2).map { try $0.decodedBody }
        let postedNotes = try bodies.map { try #require($0["note"] as? String) }
        #expect(postedNotes.map { Data($0.utf8) } == [Data(unsaved.body.utf8), Data(markdown.utf8)])
        for body in bodies {
            let position = try #require(body["position"] as? [String: Any])
            #expect(position["position_type"] as? String == "text")
            #expect(position["base_sha"] as? String == Self.base)
            #expect(position["start_sha"] as? String == Self.start)
            #expect(position["head_sha"] as? String == Self.head)
            #expect(position["old_path"] as? String == "old.txt")
            #expect(position["new_path"] as? String == "new.txt")
            #expect(position["new_line"] as? Int == 1)
            #expect(position["old_line"] == nil)
        }
    }

    private static let base = String(repeating: "a", count: 40)
    private static let start = String(repeating: "b", count: 40)
    private static let head = String(repeating: "c", count: 40)
    private static let project = HostedProject(
        provider: .gitLab, baseURL: URL(string: "https://git.example.test")!, path: "org/subgroup/repo")
    private static let revision = HostedRevision(base: base, head: head, start: start)
    private static let anchor = HostedLineAnchor(oldPath: "old.txt", newPath: "new.txt", oldLine: nil, newLine: 1)
    private static let draft = HostedDraft(id: "8", body: "Inline feedback", anchor: anchor, revision: revision)
    private static let currentVersion = #"{"version":"19.2.0-ee","enterprise":true}"#
    private static let oldVersion = #"{"version":"19.1.8-ee","enterprise":true}"#
    private static let canApprove = #"{"user_can_approve":true,"user_has_approved":false}"#
    private static let requestJSON = """
        {"iid":4,"title":"Example","author":{"id":11,"username":"author"},"source_branch":"example",
        "target_branch":"main","state":"opened","draft":false,"sha":"\(head)","changes_count":"2",
        "web_url":"https://git.example.test/org/subgroup/repo/-/merge_requests/4",
        "diff_refs":{"base_sha":"\(base)","start_sha":"\(start)","head_sha":"\(head)"}}
        """
    private static let diffJSON = """
        {"old_path":"old.txt","new_path":"new.txt","renamed_file":true,"diff":"@@ -1 +1 @@\\n-before\\n+after\\n"}
        """
    private static let positionJSON = """
        {"base_sha":"\(base)","start_sha":"\(start)","head_sha":"\(head)","position_type":"text",
         "old_path":"old.txt","new_path":"new.txt","new_line":1}
        """
    private static let draftJSON = """
        {"id":8,"note":"Inline feedback","resolve_discussion":false,"position":\(positionJSON)}
        """

    private static func preflight(
        version: String = currentVersion, serverDrafts: String = "[]", previousNotes: [String] = []
    ) -> [GitLabFixture.Response] {
        [
            response(.request, requestJSON), response(.diffs, diffJSON.array), response(.metadata, version),
            response(.approvals, canApprove), response(.user, #"{"id":12,"username":"reviewer"}"#),
            response(.drafts, serverDrafts), response(.request, requestJSON), discussion(previousNotes)
        ]
    }

    private static func resolvableNote(id: Int, resolved: Bool?) -> String {
        let state = resolved.map { #","resolved":\#($0)"# } ?? ""
        return publishedNote(id: id, body: "Discussion note")
            .replacingOccurrences(of: #""system":false"#, with: #""system":false,"resolvable":true\#(state)"#)
    }

    private static func publishedNote(id: Int, body: String, inline: Bool = false, authorID: Int = 12) -> String {
        let position = inline ? positionJSON : "null"
        return """
            {"id":\(id),"body":"\(body)","author":{"id":\(authorID),"username":"reviewer"},"system":false,"position":\(position)}
            """
    }

    private static func discussion(_ notes: [String]) -> GitLabFixture.Response {
        response(.discussions, "[{\"notes\":[\(notes.joined(separator: ","))]}]")
    }

    private static func submit(
        _ fixture: GitLabFixture, drafts: [HostedDraft] = [], summary: String = "", verdict: HostedVerdict = .comment
    ) async throws -> HostedSubmission {
        try await fixture.client.submit(
            in: project, number: 4, revision: revision, drafts: drafts, summary: summary, verdict: verdict)
    }

    private static func lastMutation(_ fixture: GitLabFixture) async throws -> GitLabFixture.Request {
        try #require(await fixture.mutations().last)
    }
}

private actor GitLabFixture {
    enum Endpoint: String, Hashable {
        case user, metadata, requests, request, diffs, discussions, approvals, reviewers, drafts, draft, publish, approve, thread, threadReply

        static func identify(_ path: [String]) -> Self? {
            switch path {
            case ["user"]: .user
            case ["metadata"]: .metadata
            case ["projects", "org/subgroup/repo", "merge_requests"]: .requests
            case ["projects", "org/subgroup/repo", "merge_requests", "4"]: .request
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "diffs"]: .diffs
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "discussions"]: .discussions
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "discussions", "thread"]: .thread
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "discussions", "thread", "notes"]: .threadReply
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "approvals"]: .approvals
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "reviewers"]: .reviewers
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "draft_notes"]: .drafts
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "draft_notes", "8"]: .draft
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "draft_notes", "bulk_publish"]: .publish
            case ["projects", "org/subgroup/repo", "merge_requests", "4", "approve"]: .approve
            default: nil
            }
        }
    }

    struct Response {
        let endpoint: Endpoint
        let json: String
        let status: Int
        let next: String?
    }

    struct Request {
        let endpoint: Endpoint
        let method: String
        let query: [URLQueryItem]
        let body: Data?

        var decodedBody: [String: Any] {
            get throws {
                let data = try #require(body)
                return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            }
        }
    }

    private var responses: [Endpoint: [Response]]
    private var calls: [Request] = []

    init(_ responses: [Response]) { self.responses = Dictionary(grouping: responses, by: \.endpoint) }

    nonisolated var client: GitLabReviewClient {
        GitLabReviewClient(http: HostedHTTPClient { method, path, query, body in
            try await self.handle(method, path: path, query: query, body: body)
        })
    }

    func requests(_ endpoint: Endpoint) -> [Request] { calls.filter { $0.endpoint == endpoint } }
    func mutations() -> [Request] { calls.filter { $0.method != "GET" } }
    func lastReadBeforePublication() -> Endpoint? {
        calls.prefix(while: { $0.endpoint != .publish }).last?.endpoint
    }

    private func handle(_ method: String, path: [String], query: [URLQueryItem], body: Data?) throws -> HostedHTTPResponse {
        let endpoint = try #require(Endpoint.identify(path), "Unexpected endpoint \(path)")
        calls.append(Request(endpoint: endpoint, method: method, query: query, body: body))
        let fixture = try #require(responses[endpoint]?.first, "No fixture response for \(endpoint)")
        responses[endpoint]?.removeFirst()
        let headers = fixture.next.map { ["x-NEXT-page": $0] } ?? [:]
        return HostedHTTPResponse(data: Data(fixture.json.utf8), headers: headers, status: fixture.status)
    }
}

private func response(
    _ endpoint: GitLabFixture.Endpoint, _ json: String = "", status: Int = 200, next: String? = nil
) -> GitLabFixture.Response {
    .init(endpoint: endpoint, json: json, status: status, next: next)
}

private extension String {
    var array: String { "[\(self)]" }
}
