import Foundation
import GitCore
import Testing

@testable import Gitter

@MainActor
struct HostedReviewSessionTests {
    private let scratch = SessionScratchDirectory()

    @Test func ambiguousReplyRequiresMatchingRefreshAndExplicitInspectionAcrossRestart() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        await first.readTask?.value
        first.selectRequest(1)
        await first.readTask?.value
        first.summary = "An earlier confirmed review."
        first.prepareSubmission()
        await first.confirmSubmission()?.value
        try #require(first.presentedSubmission?.feedbackPublished == true)
        let actions = try #require(first.snapshot?.threadActions["17"])
        first.summary = "Existing summary"
        first.verdict = .approve
        let line = HostedLineAnchor(oldPath: "é.swift", newPath: "é.swift", oldLine: nil, newLine: 1)
        try #require(await first.saveDraft(body: "Existing draft", anchor: line))
        first.beginThreadReply(to: actions)
        let composer = try #require(first.threadReply)
        await client.completeThreadWrite(with: .ambiguous)
        let reply = "Exact **reply** e\u{301}\n"
        #expect(!(await first.postThreadReply(reply, presented: composer)))
        #expect(await client.threadWrites == [.reply(reply)])
        #expect(first.needsReconciliation)
        #expect(first.presentedSubmission == nil)
        #expect(first.threadReply == nil)
        #expect(first.replyRecoveries.first?.body.utf8.elementsEqual(reply.utf8) == true)
        #expect(first.verdict == .approve)

        let restarted = try makeSession(client: client, services: services)
        await restarted.readTask?.value
        await client.failNextSnapshot()
        restarted.selectRequest(1)
        await restarted.readTask?.value
        #expect(restarted.replyRecoveries.first?.body.utf8.elementsEqual(reply.utf8) == true)
        #expect(restarted.needsReconciliation)
        #expect(!restarted.reconciled)
        restarted.acknowledgeReconciliation()
        restarted.beginThreadReply(to: actions)
        #expect(restarted.threadReply == nil)
        #expect(await client.threadWrites == [.reply(reply)])

        restarted.refresh()
        await restarted.readTask?.value
        #expect(restarted.reconciled)
        restarted.beginThreadReply(to: actions)
        #expect(restarted.threadReply == nil)
        #expect(await client.threadWrites == [.reply(reply)])
        restarted.acknowledgeReconciliation()
        #expect(!restarted.needsReconciliation)
        #expect(restarted.replyRecoveries.first?.body.utf8.elementsEqual(reply.utf8) == true)
        #expect(restarted.summary == "Existing summary")
        #expect(restarted.drafts.map(\.body) == ["Existing draft"])
        #expect(await client.threadWrites == [.reply(reply)])

        restarted.beginThreadReply(to: actions)
        let newComposer = try #require(restarted.threadReply)
        #expect(await restarted.postThreadReply("Deliberate new reply", presented: newComposer))
        #expect(await client.threadWrites == [.reply(reply), .reply("Deliberate new reply")])
    }

    @Test func keepsEachUncertainReplyInOrderAndClearsOnlyTheChosenCopy() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        await first.readTask?.value
        first.selectRequest(1)
        await first.readTask?.value

        let firstThread = try #require(first.snapshot?.threadActions["17"])
        let secondThread = try #require(first.snapshot?.threadActions["25"])
        first.beginThreadReply(to: firstThread)
        let firstEditor = try #require(first.threadReply)
        await client.completeThreadWrite(with: .ambiguous)
        #expect(!(await first.postThreadReply("First copy", presented: firstEditor)))
        let firstID = try #require(first.replyRecoveries.first?.id)

        first.refresh()
        await first.readTask?.value
        try #require(first.reconciled)
        first.acknowledgeReconciliation()
        first.beginThreadReply(to: secondThread)
        let secondEditor = try #require(first.threadReply)
        await client.completeThreadWrite(with: .ambiguous)
        #expect(!(await first.postThreadReply("Second copy", presented: secondEditor)))
        let secondID = try #require(first.replyRecoveries.last?.id)
        #expect(firstID != secondID)
        #expect(await client.threadWrites == [.reply("First copy"), .reply("Second copy")])

        let restarted = try makeSession(client: client, services: services)
        await restarted.readTask?.value
        restarted.selectRequest(1)
        await restarted.readTask?.value
        #expect(restarted.replyRecoveries.map(\.id) == [firstID, secondID])
        #expect(restarted.replyRecoveries.map(\.target) == [firstThread.target, secondThread.target])
        #expect(restarted.replyRecoveries.map(\.body) == ["First copy", "Second copy"])
        try #require(restarted.reconciled)
        restarted.clearReplyRecovery(firstID)
        #expect(restarted.replyRecoveries.map(\.id) == [firstID, secondID])
        restarted.acknowledgeReconciliation()

        restarted.beginThreadReply(to: secondThread)
        let thirdEditor = try #require(restarted.threadReply)
        #expect(await restarted.postThreadReply("Successful new post", presented: thirdEditor))
        #expect(restarted.replyRecoveries.map(\.id) == [firstID, secondID])
        restarted.beginThreadReply(to: firstThread)
        let fourthEditor = try #require(restarted.threadReply)
        await client.completeThreadWrite(with: .permissionDenied)
        #expect(!(await restarted.postThreadReply("Refused new post", presented: fourthEditor)))
        #expect(restarted.replyRecoveries.map(\.id) == [firstID, secondID])
        restarted.cancelThreadReply(fourthEditor)

        restarted.clearReplyRecovery(firstID)
        #expect(restarted.replyRecoveries.map(\.id) == [secondID])
        #expect(restarted.replyRecoveries.map(\.body) == ["Second copy"])
        #expect(await client.threadWrites == [
            .reply("First copy"), .reply("Second copy"), .reply("Successful new post"), .reply("Refused new post"),
        ])
        restarted.refresh()
        await restarted.readTask?.value
        #expect(restarted.replyRecoveries.map(\.id) == [secondID])
    }

    @Test func threadWriteSharesGateAndConfirmedOutcomeSurvivesFailedRefresh() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            let actions = try #require(session.snapshot?.threadActions["17"])
            try #require(session.canReply(to: actions))
            session.beginThreadReply(to: actions)
        }
        let firstEditor = try #require(first.threadReply)
        let secondEditor = try #require(second.threadReply)
        let connection = try #require(first.connection)
        let scope = HostedDraftScope(project: firstEditor.actions.target.project, accountID: connection.identity.id, number: 1)
        let winningReply = "Winner e\u{301}\r\n"
        let block = SessionReadBlock()
        await client.holdThreadWrite(at: block)
        let posting = Task { await first.postThreadReply(winningReply, presented: firstEditor) }
        await block.waitUntilStarted()

        let checkpoint = try? services.drafts.load(scope)
        let copy = checkpoint?.replyRecoveries?.first
        #expect(checkpoint?.uncertainty != nil)
        #expect(copy?.id != nil)
        #expect(copy?.id == checkpoint?.uncertainty)
        #expect(copy?.target == firstEditor.actions.target)
        #expect(copy?.body.utf8.elementsEqual(winningReply.utf8) == true)

        #expect(!(await second.postThreadReply("Contender", presented: secondEditor)))
        #expect(second.issue == .busy)
        #expect(second.threadReply?.id == secondEditor.id)
        #expect(await client.threadWrites == [.reply(winningReply)])

        await client.failNextSnapshot()
        await block.release()
        #expect(await posting.value)
        #expect(first.issue == .review(.transport))
        #expect(first.threadOutcome == .replyPosted)
        #expect(!first.needsReconciliation)
        #expect(first.threadReply == nil)
        #expect(!(await second.postThreadReply("Stale editor", presented: secondEditor)))
        #expect(await client.threadWrites == [.reply(winningReply)])
    }

    @Test(arguments: ["root", "revision", "account", "closed", "storage", "forbidden"])
    func threadReplyRetainsItsEditorWhenTheRequestOrWriteIsRefused(change: String) async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let session = try makeSession(client: client, services: services)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        let actions = try #require(session.snapshot?.threadActions["17"])
        session.beginThreadReply(to: actions)
        let editor = try #require(session.threadReply)
        defer {
            if change == "storage" {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scratch.url.path)
            }
        }
        switch change {
        case "root": await client.changeThreadRoot()
        case "revision": await client.advance()
        case "account": await client.changeAccount()
        case "closed": await client.setThreadRequestClosed()
        case "storage":
            try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o500])
            let account = try #require(session.connection)
            let scope = HostedDraftScope(project: actions.target.project, accountID: account.identity.id, number: 1)
            #expect(try services.drafts.load(scope).uncertainty == nil)
        default: await client.completeThreadWrite(with: .permissionDenied)
        }

        #expect(!(await session.postThreadReply("Keep this text in the editor", presented: editor)))
        #expect(session.threadReply?.id == editor.id)
        #expect(!session.needsReconciliation)
        #expect(await client.threadWrites == (change == "forbidden" ? [.reply("Keep this text in the editor")] : []))
        if change == "storage" { #expect(session.issue == .draftStorage) }
        if change == "forbidden" {
            #expect(await session.postThreadReply("Corrected reply", presented: editor))
            #expect(await client.threadWrites == [.reply("Keep this text in the editor"), .reply("Corrected reply")])
        }
    }

    @Test func resolutionStateChangeRefusesTheDisplayedAction() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        let actions = try #require(session.snapshot?.threadActions["17"])
        #expect(session.canSetThreadResolved(true, on: actions))
        await client.setThreadResolved(true)

        #expect(!(await session.setThreadResolved(true, on: actions)))
        #expect(await client.threadWrites.isEmpty)
        session.refresh()
        await session.readTask?.value
        let refreshed = try #require(session.snapshot?.threadActions["17"])
        #expect(session.canSetThreadResolved(false, on: refreshed))
        #expect(await session.setThreadResolved(false, on: refreshed))
        #expect(await client.threadWrites == [.setResolved(false)])
        #expect(session.threadOutcome == .reopened)
        #expect(session.resolutionAttempt == nil)
        #expect(!session.needsReconciliation)
    }

    @Test(arguments: [false, true]) func uncertainResolutionKeepsItsExactAttemptUntilAcknowledged(desired: Bool) async throws {
        let client = SessionReviewClient()
        await client.setThreadResolved(!desired)
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        await first.readTask?.value
        first.selectRequest(1)
        await first.readTask?.value
        let actions = try #require(first.snapshot?.threadActions["17"])
        let connection = try #require(first.connection)
        let scope = HostedDraftScope(project: actions.target.project, accountID: connection.identity.id, number: 1)
        await client.completeThreadWrite(with: .ambiguous)
        #expect(!(await first.setThreadResolved(desired, on: actions)))
        #expect(first.threadOutcome == nil)
        #expect(await client.threadWrites == [.setResolved(desired)])
        let record = try services.drafts.load(scope)
        let attempt = try #require(record.resolutionAttempt)
        #expect(attempt.target == actions.target)
        #expect(attempt.desired == desired)
        #expect(attempt.id == record.uncertainty)

        let restarted = try makeSession(client: client, services: services)
        await restarted.readTask?.value
        await client.setIdentityOffline(true)
        restarted.selectRequest(1)
        await restarted.readTask?.value
        #expect(restarted.resolutionAttempt == attempt)
        #expect(restarted.needsReconciliation)
        #expect(!restarted.reconciled)
        restarted.acknowledgeReconciliation()
        #expect(restarted.resolutionAttempt == attempt)

        await client.setIdentityOffline(false)
        restarted.refresh()
        await restarted.readTask?.value
        #expect(restarted.resolutionAttempt == attempt)
        #expect(restarted.reconciled)
        restarted.acknowledgeReconciliation()
        #expect(restarted.resolutionAttempt == nil)
        #expect(!restarted.needsReconciliation)
        let cleared = try services.drafts.load(scope)
        #expect(cleared.resolutionAttempt == nil)
        #expect(cleared.uncertainty == nil)
        #expect(await client.threadWrites == [.setResolved(desired)])
    }

    @Test func unreadableRecoveryRemainsVisibleWhenIdentityIsOffline() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let session = try makeSession(client: client, services: services)
        await session.readTask?.value
        let project = try #require(session.project)
        let connection = try #require(session.connection)
        let scope = HostedDraftScope(project: project, accountID: connection.identity.id, number: 1)
        try services.drafts.save(HostedDraftRecord(), for: scope)
        let saved = try #require(FileManager.default.contentsOfDirectory(at: scratch.url,
            includingPropertiesForKeys: nil).first)
        try Data("{".utf8).write(to: saved)

        await client.setIdentityOffline(true)
        session.selectRequest(1)
        await session.readTask?.value

        #expect(session.issue == .draftStorage)
        #expect(await client.offlineIdentityChecks == 1)
        #expect(!session.canEdit)
    }

    @Test func staleReplyContextCannotCloseTheNewEditor() async throws {
        let session = try makeSession(client: SessionReviewClient())
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        let actions = try #require(session.snapshot?.threadActions["17"])
        session.beginThreadReply(to: actions)
        let oldEditor = try #require(session.threadReply)
        session.cancelThreadReply(oldEditor)

        session.beginThreadReply(to: actions)
        let newEditor = try #require(session.threadReply)
        #expect(newEditor.id != oldEditor.id)
        session.cancelThreadReply(oldEditor)
        #expect(session.threadReply?.id == newEditor.id)
        session.cancelThreadReply(newEditor)
        #expect(session.threadReply == nil)
    }

    @Test func olderDraftRecordDecodesWithoutReplyRecovery() throws {
        let data = Data(#"{"drafts":[{"id":"earlier","body":"Existing **draft** e\u0301"}],"summary":"Existing e\u0301 summary"}"#.utf8)
        let record = try JSONDecoder().decode(HostedDraftRecord.self, from: data)
        #expect(record.drafts.first?.body.utf8.elementsEqual("Existing **draft** e\u{301}".utf8) == true)
        #expect(record.summary.utf8.elementsEqual("Existing e\u{301} summary".utf8))
        #expect(record.replyRecoveries == nil)
        #expect(record.resolutionAttempt == nil)
    }

    @Test func unsettledSummaryKeepsItsRequestUntilResolved() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        let project = try #require(session.project)
        let account = try #require(session.connection)
        let scope = HostedDraftScope(project: project, accountID: account.identity.id, number: 1)
        session.summary = "Saved summary"
        try #require(session.canPrepareSubmission)

        session.setSummaryUnsettled(true, for: scope)
        session.selectRequest(2)
        session.beginRequestLink()
        session.refresh()
        session.prepareSubmission()
        let path = Data("e\u{301}.swift".utf8)
        session.selectPath(path)

        #expect(session.number == 1)
        #expect(session.summary == "Saved summary")
        #expect(session.readTask == nil)
        #expect(session.requestLink == nil)
        #expect(session.confirmation == nil)
        #expect(session.selectedPath == path)
        #expect(session.canEdit)

        session.summary = "Resolved summary"
        session.setSummaryUnsettled(false, for: scope)
        session.prepareSubmission()
        #expect(session.confirmation?.summary == "Resolved summary")
        session.cancelSubmission()
        session.selectRequest(2)
        await session.readTask?.value
        session.setSummaryUnsettled(true, for: scope)
        #expect(session.number == 2)
        #expect(session.summary.isEmpty)
        #expect(!session.hasUnsettledSummary)
        #expect(session.canChangeTarget)
    }

    @Test func accountRemovalKeepsUnsettledSummaryAvailableUntilDiscard() async throws {
        let client = SessionReviewClient()
        let account = HostedConnection(provider: .gitHub, baseURL: HostedRemote.gitHubBase, identity: SessionReviewClient.account)
        var connected = [account]
        let services = HostedReviewServices(connections: { connected }, makeClient: { _ in client },
                                            drafts: HostedDraftStore(directory: scratch.url))
        let session = try makeSession(client: client, services: services)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        let project = try #require(session.project)
        let scope = HostedDraftScope(project: project, accountID: account.identity.id, number: 1)
        session.summary = "Saved summary"
        session.setSummaryUnsettled(true, for: scope)

        connected = []
        session.connectionsChanged()
        session.summary = "Attempted save"

        #expect(session.number == 1)
        #expect(session.connection == account)
        #expect(session.summary == "Saved summary")
        #expect(session.summaryContextExpired)
        #expect(!session.canEdit)
        session.setSummaryUnsettled(false, for: scope)
        #expect(session.connection == nil)
        #expect(session.snapshot == nil)
        #expect(!session.summaryContextExpired)
        #expect(session.canChangeTarget)
    }

    @Test func cancelAndSwitchDiscardsLateSnapshot() async throws {
        let client = SessionReviewClient()
        let block = SessionReadBlock()
        await client.hold(number: 1, at: block)
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        let oldRead = try #require(session.readTask)
        await block.waitUntilStarted()
        session.selectRequest(2)
        await session.readTask?.value
        #expect(session.snapshot?.request.number == 2)
        await block.release()
        await oldRead.value
        #expect(session.snapshot?.request.number == 2)
        #expect(!session.isReading)
    }

    @Test func pastedRequestRecoversCancelledOpenRequestList() async throws {
        let client = SessionReviewClient()
        let block = SessionReadBlock()
        await client.holdFirstRoster(at: block)
        let session = try makeSession(client: client)
        let oldRead = try #require(session.readTask)
        await block.waitUntilStarted()
        session.beginRequestLink()
        let sheet = try #require(session.requestLink)
        #expect(session.submitRequestLink("https://github.com/org/repo/pull/2", presented: sheet))
        await session.readTask?.value
        await block.release()
        await oldRead.value
        #expect(session.snapshot?.request.number == 2)
        #expect(session.requests.map(\.number) == [1, 2])
    }

    @Test func requestLinkValidatesProjectAndKeepsTheSelectedFile() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        let path = Data("e\u{301}.swift".utf8)
        session.selectPath(path)
        try #require(session.selectedPath == path)

        session.beginRequestLink()
        let sheet = try #require(session.requestLink)
        #expect(!session.submitRequestLink("https://github.com/org/other/pull/2", presented: sheet))
        #expect(session.requestLink?.id == sheet.id)
        #expect(session.issue == nil)
        #expect(session.snapshot?.request.number == 1)
        #expect(session.selectedPath == path)

        session.cancelRequestLink()
        #expect(session.requestLink == nil)
        #expect(session.selectedPath == path)

        session.beginRequestLink()
        let reopenedSheet = try #require(session.requestLink)
        #expect(!session.submitRequestLink("https://github.com/org/repo/pull/2", presented: sheet))
        #expect(session.requestLink?.id == reopenedSheet.id)
        await client.advance()
        #expect(session.submitRequestLink(" \nhttps://github.com/org/repo/pull/1\t ", presented: reopenedSheet))
        await session.readTask?.value
        #expect(session.requestLink == nil)
        #expect(session.snapshot?.request.number == 1)
        #expect(session.snapshot?.revision.head == "second")
        #expect(session.selectedPath == path)
    }

    @Test func requestLinkBlocksNavigationAndReplaysAccountRemoval() async throws {
        let client = SessionReviewClient()
        let account = HostedConnection(provider: .gitHub, baseURL: HostedRemote.gitHubBase, identity: SessionReviewClient.account)
        var connected = [account]
        let services = HostedReviewServices(connections: { connected }, makeClient: { _ in client },
                                            drafts: HostedDraftStore(directory: scratch.url))
        let session = try makeSession(client: client, services: services)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.verdict = .approve
        try #require(session.canPrepareSubmission)
        session.prepareSubmission()
        try #require(session.confirmation != nil)
        session.beginRequestLink()
        #expect(session.requestLink == nil)
        session.cancelSubmission()
        session.isDraftEditorOpen = true
        session.beginRequestLink()
        #expect(session.requestLink == nil)
        session.isDraftEditorOpen = false

        session.beginRequestLink()
        let sheet = try #require(session.requestLink)
        session.selectRequest(2)
        session.refresh()
        session.prepareSubmission()
        #expect(session.number == 1)
        #expect(session.readTask == nil)
        #expect(session.confirmation == nil)
        #expect(!session.canEdit)

        connected = []
        session.connectionsChanged()
        #expect(session.connection == account)
        #expect(!session.submitRequestLink("https://github.com/org/repo/pull/2", presented: sheet))
        #expect(session.requestLink == nil)
        #expect(session.connection == nil)
        #expect(session.snapshot == nil)
        #expect(session.readTask == nil)
        #expect(session.issue == .noConnection)
    }

    @Test func requestLinkPromptsForAReplacementAccountWithoutReadingUnderIt() async throws {
        let client = SessionReviewClient()
        let account = HostedConnection(provider: .gitHub, baseURL: HostedRemote.gitHubBase, identity: SessionReviewClient.account)
        let alternate = HostedConnection(provider: .gitHub, baseURL: HostedRemote.gitHubBase,
                                          identity: HostedIdentity(id: "alternate", username: "another-reviewer"))
        var connected = [account, alternate]
        let services = HostedReviewServices(connections: { connected }, makeClient: { _ in client },
                                            drafts: HostedDraftStore(directory: scratch.url))
        let session = try makeSession(client: client, services: services)
        session.selectConnection(account)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        try #require(session.snapshot?.request.number == 1)

        session.beginRequestLink()
        let sheet = try #require(session.requestLink)
        connected = [alternate]
        session.connectionsChanged()
        #expect(!session.submitRequestLink("https://github.com/org/repo/pull/2", presented: sheet))
        #expect(session.requestLink == nil)
        #expect(session.connection == nil)
        #expect(session.snapshot == nil)
        #expect(session.readTask == nil)
        #expect(session.connections == [alternate])
        #expect(session.issue == .chooseAnotherAccount)
        session.connectionsChanged()
        #expect(session.issue == .chooseAnotherAccount)
    }

    @Test func selectsByteDistinctPathsAndReanchorsStaleDraftExplicitly() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        let path = Data("e\u{301}.swift".utf8)
        session.selectPath(path)
        let file = try #require(session.selectedFile)
        #expect(Array(file.displayPath.utf8) == [101, 204, 129, 46, 115, 119, 105, 102, 116])
        let line = try #require(file.parsedDiff?.hunks.first?.lines.last)
        let anchor = HostedLineAnchor(oldPath: file.oldPath, newPath: file.newPath,
                                      oldLine: line.oldNumber, newLine: line.newNumber)
        #expect(await session.saveDraft(body: "local draft", anchor: anchor))
        let earlier = try #require(session.drafts.first)
        let originalRow = try #require(session.inlineFeedback.files[path]?.rows[line.id])
        #expect(originalRow.drafts == [earlier])
        session.summary = "review"

        session.refresh()
        await session.readTask?.value
        #expect(session.inlineFeedback.files[path]?.rows[line.id]?.id == originalRow.id)

        await client.advance()
        session.refresh()
        await session.readTask?.value
        #expect(session.selectedPath == path)
        #expect(!session.canPrepareSubmission)
        #expect(session.drafts.first?.revision?.head == "first")
        #expect(session.inlineFeedback.files[path] == nil)
        #expect(session.inlineFeedback.unavailableDrafts == [earlier])
        #expect(await session.saveDraft(body: earlier.body, anchor: anchor, editing: earlier))
        let moved = try #require(session.drafts.first)
        #expect(moved.revision?.head == "second")
        #expect(session.inlineFeedback.files[path]?.rows[line.id]?.drafts == [moved])
        #expect(session.inlineFeedback.unavailableDrafts.isEmpty)
        #expect(session.canPrepareSubmission)
        #expect(await session.deleteDraft(moved))
        #expect(session.inlineFeedback.files.isEmpty)
    }

    @Test func gitLabServerPathAliasesKeepAddedAndDeletedAnchorsCurrent() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        let revision = HostedRevision(base: "base", head: "first", start: "start")
        let added = HostedDraft(id: "17", body: "an added line",
            anchor: HostedLineAnchor(oldPath: "Added.swift", newPath: "Added.swift", oldLine: nil, newLine: 1),
            revision: revision)
        let deleted = HostedDraft(id: "18", body: "a deleted line",
            anchor: HostedLineAnchor(oldPath: "Deleted.swift", newPath: "Deleted.swift", oldLine: 1, newLine: nil),
            revision: revision)
        await client.setPending([added, deleted])
        let session = try makeSession(client: client, provider: .gitLab)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        #expect(session.canKeepDraftAnchor(added))
        #expect(session.canKeepDraftAnchor(deleted))
        #expect(session.inlineFeedback.files[Data("Added.swift".utf8)]?.rows[0]?.drafts == [added])
        #expect(session.inlineFeedback.files[Data("Deleted.swift".utf8)]?.rows[0]?.drafts == [deleted])
        #expect(session.canPrepareSubmission)
        session.prepareSubmission()
        #expect(session.confirmation?.drafts == [added, deleted])
        session.cancelSubmission()
        await client.setPending([deleted])
        session.refresh()
        await session.readTask?.value
        #expect(session.inlineFeedback.files[Data("Added.swift".utf8)] == nil)
        #expect(session.inlineFeedback.files[Data("Deleted.swift".utf8)]?.rows[0]?.drafts == [deleted])
    }

    @Test func browserOnlyPendingDraftDisablesBatchAndEditing() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        let note = HostedDraft(id: "22", body: "", anchor: nil, revision: nil, requiresBrowser: true)
        await client.setPending([note])
        let session = try makeSession(client: client, provider: .gitLab)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.summary = "proposed feedback"
        #expect(!session.canPrepareSubmission)
        #expect(!session.canKeepDraftAnchor(note))
        #expect(!(await session.saveDraft(body: "rewritten", anchor: nil, editing: note)))
        #expect(!(await session.deleteDraft(note)))
        #expect(session.issue == .review(.unsupported))
    }

    @Test func expiredConfirmationInAnotherWindowLeavesChangedDraftsUnsent() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
        }
        first.summary = "agreed first summary"
        first.prepareSubmission()
        let confirmed = try #require(first.confirmation)
        second.refresh()
        await second.readTask?.value
        second.summary = "changed in another window"

        await first.confirmSubmission()?.value

        #expect(confirmed.summary == "agreed first summary")
        #expect(await client.submissions.isEmpty)
        #expect(first.issue == .review(.draftsChanged))
        #expect(second.summary == "changed in another window")
    }

    @Test func staleSummaryEditPreservesNewerText() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
        }
        first.summary = "newer text"
        let file = try #require(first.selectedFile)
        let path = Data(file.displayPath.utf8)
        let line = try #require(file.parsedDiff?.hunks.first?.lines.last)
        let anchor = HostedLineAnchor(oldPath: file.oldPath, newPath: file.newPath,
                                      oldLine: line.oldNumber, newLine: line.newNumber)
        try #require(await first.saveDraft(body: "Draft from the first window", anchor: anchor))
        let draft = try #require(first.drafts.first)
        #expect(second.inlineFeedback.files[path] == nil)
        second.summary = "a stale editor change"
        #expect(second.issue == .review(.draftsChanged))
        #expect(second.summary == "newer text")
        #expect(second.drafts == [draft])
        #expect(second.inlineFeedback.files[path]?.rows[line.id]?.drafts == [draft])
        let project = try #require(second.project)
        let account = try #require(second.connection)
        let scope = HostedDraftScope(project: project, accountID: account.identity.id, number: 1)
        second.setSummaryUnsettled(true, for: scope)
        second.reportUnsettledSummary()
        #expect(second.presentedIssue == .unsettledSummary)
        second.refresh()
        #expect(second.readTask == nil)

        second.setSummaryUnsettled(false, for: scope)
        #expect(second.presentedIssue == .review(.draftsChanged))
        #expect(!second.canEdit)
        second.refresh()
        await second.readTask?.value
        #expect(second.canEdit)
        #expect(second.summary == "newer text")
        first.refresh()
        await first.readTask?.value
        #expect(first.summary == "newer text")
    }

    @Test func ambiguousReviewPreservesTextAndRequiresFreshReadBeforeRetry() async throws {
        let client = SessionReviewClient()
        await client.failSubmission(.ambiguous)
        let services = makeServices(client: client)
        let original = try makeSession(client: client, services: services)
        await original.readTask?.value
        original.selectRequest(1)
        await original.readTask?.value
        original.summary = "Keep this text"
        original.prepareSubmission()
        await original.confirmSubmission()?.value

        #expect(original.needsReconciliation)
        #expect(!original.reconciled)
        #expect(!original.canPrepareSubmission)

        let reopened = try makeSession(client: client, services: services)
        await reopened.readTask?.value
        reopened.selectRequest(1)
        await reopened.readTask?.value
        #expect(reopened.summary == "Keep this text")
        #expect(reopened.reconciled)
        #expect(!reopened.canPrepareSubmission)
        reopened.acknowledgeReconciliation()
        #expect(reopened.canPrepareSubmission)
        #expect(await client.submissions.count == 1)
    }

    @Test func uncertainGitLabFeedbackKeepsSummaryAndDisablesRetry() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        await client.setUncertainPublication()
        let note = HostedDraft(id: "19", body: "Recover this exact draft", anchor: nil, revision: nil)
        await client.setPending([note])
        let session = try makeSession(client: client, provider: .gitLab)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.summary = "Check remote feedback before retry"
        session.prepareSubmission()
        await session.confirmSubmission()?.value

        #expect(session.submission?.feedbackPublished == true)
        #expect(session.needsReconciliation)
        #expect(!session.reconciled)
        #expect(!session.canPrepareSubmission)
        #expect(!session.canRetryApproval)
        #expect(session.summary == "Check remote feedback before retry")
        #expect(session.drafts.isEmpty)
        #expect(session.recoveryDrafts == [note])

        session.refresh()
        await session.readTask?.value
        session.acknowledgeReconciliation()
        #expect(session.recoveryDrafts == [note])
        session.prepareSubmission()
        #expect(session.confirmation?.drafts.isEmpty == true)
        session.cancelSubmission()
        session.clearRecoveryDrafts()
        #expect(session.recoveryDrafts.isEmpty)
    }

    @Test func uncertainAndStaleGitLabSavesPreserveDistinctRecoveryBodies() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        let services = makeServices(client: client, provider: .gitLab)
        let session = try makeSession(client: client, provider: .gitLab, services: services)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        let file = try #require(session.selectedFile)
        let line = try #require(file.parsedDiff?.hunks.first?.lines.last)
        let anchor = HostedLineAnchor(oldPath: file.oldPath, newPath: file.newPath,
                                      oldLine: line.oldNumber, newLine: line.newNumber)

        await client.failDraftSave(.ambiguous)
        #expect(!(await session.saveDraft(body: "first uncertain save", anchor: anchor)))
        #expect(session.draftOutcome == nil)
        #expect(session.needsReconciliation)
        #expect(session.recoveryDrafts.map(\.body) == ["first uncertain save"])
        #expect(session.recoveryDrafts.first?.anchor == anchor)
        session.refresh()
        await session.readTask?.value
        session.acknowledgeReconciliation()

        await client.advance()
        #expect(!(await session.saveDraft(body: "stale save", anchor: anchor)))
        #expect(session.issue == .review(.revisionChanged))
        #expect(!session.needsReconciliation)
        #expect(session.recoveryDrafts.map(\.body) == ["first uncertain save", "stale save"])

        let reopened = try makeSession(client: client, provider: .gitLab, services: services)
        await reopened.readTask?.value
        reopened.selectRequest(1)
        await reopened.readTask?.value
        #expect(reopened.drafts.isEmpty)
        #expect(reopened.recoveryDrafts.map(\.body) == ["first uncertain save", "stale save"])
        #expect(reopened.recoveryDrafts.allSatisfy { !reopened.canKeepDraftAnchor($0) })
    }

    @Test func refreshesOpenRequestsWhileKeepingTheSelectedRequest() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        await client.setOpenRequests([3])
        session.refresh()
        await session.readTask?.value
        #expect(session.hasLoadedRequests)
        #expect(session.requests.map(\.number) == [3])
        #expect(session.snapshot?.request.number == 1)
    }

    @Test func keepsLegacyGitLabSummaryVisibleButRefusesUnsupportedSubmission() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        let session = try makeSession(client: client, provider: .gitLab)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.summary = "draft summary"
        session.verdict = .approve
        await client.setSupportsSummary(false)
        session.refresh()
        await session.readTask?.value
        #expect(session.summary == "draft summary")
        #expect(session.snapshot?.supportsSummary == false)
        #expect(!session.canPrepareSubmission)
        session.summary = ""
        #expect(session.canPrepareSubmission)
    }

    @Test func onlyTheVisibleConfirmationCanStartAWrite() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.verdict = .approve
        session.prepareSubmission()
        let canceled = try #require(session.confirmation)
        session.cancelSubmission()
        #expect(session.confirmSubmission(canceled) == nil)
        session.prepareSubmission()
        let new = try #require(session.confirmation)
        #expect(session.confirmSubmission(canceled) == nil)
        #expect(session.confirmation?.id == new.id)
        #expect(await client.submissions.isEmpty)
        await session.confirmSubmission(new)?.value
        #expect(await client.submissions.count == 1)
    }

    @Test func pendingConnectionInvalidationReplaysAfterCancel() async throws {
        let client = SessionReviewClient()
        let account = HostedConnection(provider: .gitHub, baseURL: HostedRemote.gitHubBase, identity: SessionReviewClient.account)
        var connected = [account]
        let services = HostedReviewServices(connections: { connected }, makeClient: { _ in client },
                                            drafts: HostedDraftStore(directory: scratch.url))
        let session = try makeSession(client: client, services: services)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.verdict = .approve
        session.prepareSubmission()
        connected = []
        session.connectionsChanged()
        #expect(session.connection == account)
        session.cancelSubmission()
        #expect(session.connection == nil)
        #expect(session.snapshot == nil)
    }

    @Test func readStartingDuringWriteCannotClearUncertainOutcome() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
        }
        let writeBlock = SessionReadBlock()
        let readBlock = SessionReadBlock()
        await client.failSubmission(.ambiguous)
        await client.holdSubmission(at: writeBlock)
        first.verdict = .approve
        first.prepareSubmission()
        let write = try #require(first.confirmSubmission())
        await writeBlock.waitUntilStarted()

        await client.hold(number: 1, at: readBlock)
        second.refresh()
        await readBlock.waitUntilStarted()
        await writeBlock.release()
        await write.value
        await readBlock.release()
        await second.readTask?.value
        #expect(second.needsReconciliation)
        #expect(!second.reconciled)
        second.refresh()
        await second.readTask?.value
        #expect(second.reconciled)
    }

    @Test func partialGitLabApprovalRetriesWithoutRepublishing() async throws {
        let client = SessionReviewClient(provider: .gitLab)
        await client.setPartialApproval()
        let services = makeServices(client: client, provider: .gitLab)
        let session = try makeSession(client: client, provider: .gitLab, services: services)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.summary = "Send once"
        session.verdict = .approve
        session.prepareSubmission()
        await session.confirmSubmission()?.value

        #expect(session.submission?.feedbackPublished == true)
        #expect(session.submission?.verdictApplied == false)
        #expect(session.summary.isEmpty)
        #expect(session.canRetryApproval)
        let reopened = try makeSession(client: client, provider: .gitLab, services: services)
        await reopened.readTask?.value
        reopened.selectRequest(1)
        await reopened.readTask?.value
        #expect(reopened.submission == nil)
        #expect(reopened.canRetryApproval)
        reopened.prepareSubmission(approvalOnly: true)
        await reopened.confirmSubmission()?.value
        let calls = await client.submissions
        #expect(calls.map(\.summary) == ["Send once", ""])
        #expect(calls.map(\.drafts) == [[], []])
        #expect(calls.map(\.verdict) == [.approve, .approve])
        #expect(reopened.submission?.verdictApplied == true)
        #expect(!reopened.canRetryApproval)
    }

    @Test func providerWriteOutcomeRemainsVisibleWhenReloadFails() async throws {
        let client = SessionReviewClient()
        let session = try makeSession(client: client)
        await session.readTask?.value
        session.selectRequest(1)
        await session.readTask?.value
        session.verdict = .approve
        session.prepareSubmission()
        await client.failNextSnapshot()
        await session.confirmSubmission()?.value

        #expect(session.submission?.verdictApplied == true)
        #expect(session.snapshot?.request.number == 1)
        #expect(session.issue == .review(.transport))
        #expect(!session.canEdit)

        session.refresh()
        await session.readTask?.value
        #expect(session.canEdit)
    }

    @Test func completedApprovalInvalidatesAnotherWindowsEmptyConfirmation() async throws {
        let client = SessionReviewClient()
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            session.verdict = .approve
            session.prepareSubmission()
        }
        await first.confirmSubmission()?.value
        #expect(first.submission?.verdictApplied == true)
        await second.confirmSubmission()?.value
        #expect(second.issue == .review(.draftsChanged))
        #expect(await client.submissions.count == 1)
    }

    @Test func concurrentWindowsRefuseSecondWriteForSameReview() async throws {
        let client = SessionReviewClient()
        let block = SessionReadBlock()
        await client.holdSubmission(at: block)
        let services = makeServices(client: client)
        let first = try makeSession(client: client, services: services)
        let second = try makeSession(client: client, services: services)
        for session in [first, second] {
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            session.verdict = .approve
            session.prepareSubmission()
        }
        let write = try #require(first.confirmSubmission())
        await block.waitUntilStarted()
        #expect(first.isWriting)
        await second.confirmSubmission()?.value
        #expect(second.issue == .busy)
        await block.release()
        await write.value
        #expect(await client.submissions.count == 1)
    }

    #if !SWIFT_PACKAGE
        @Test(.leavesTheRealDefaultsAlone, .timeLimit(.minutes(10)))
        func pendingPullKeepsItsDecisionAndFetchStillAllowsHostedReview() async throws {
            let repo = try ScratchRepo()
            defer { repo.remove() }
            try repo.commit("base.txt", "base\n", "base")
            let bare = try repo.makeBareRemote()
            try repo.git("remote", "add", "origin", bare.path)
            try repo.git("push", "-u", "origin", "main")
            try repo.commit("remote.txt", "remote\n", "remote change")
            try repo.git("push", "origin", "main")
            try repo.git("reset", "--hard", "HEAD~1")
            try repo.git("update-ref", "refs/remotes/origin/main", "HEAD")
            try repo.commit("local.txt", "local\n", "local change")
            try repo.git("remote", "add", "review", "https://github.com/org/repo.git")

            let backend = TestBackend()
            let (store, cleanup) = await openedTestStore(repo, backend: backend)
            defer { cleanup() }
            defer { await releaseAndSettle([backend], [store]) }
            let services = makeServices(client: SessionReviewClient())
            try #require(store.canEnterHostedReview)

            let pull = backend.hold(.fetch)
            store.pull()
            try #require(await waitUntil("the pull fetch is parked") { pull.waiting })
            #expect(store.remoteActivity?.kind == .pull)
            #expect(!store.canEnterHostedReview)
            store.enterHostedReview(services: services)
            #expect(store.hostedReview == nil)
            pull.release()
            await waitUntilIdle(store)
            let review = try #require(store.pullConfirmation?.review)
            #expect(review.upstreamName == "origin/main" && review.ahead == 1 && review.behind == 1)

            store.activeSheet = nil
            let fetch = backend.hold(.fetch)
            store.fetch(remote: "origin")
            try #require(await waitUntil("the fetch is parked") { fetch.waiting })
            #expect(store.remoteActivity?.kind == .fetch)
            try #require(store.canEnterHostedReview)
            store.enterHostedReview(services: services)
            let session = try #require(store.hostedReview)
            #expect(session.projects.map(\.path) == ["org/repo"])
            fetch.release()
            await waitUntilIdle(store)
        }

        @Test(.leavesTheRealDefaultsAlone) func hostedAndLocalSheetsDoNotOverlap() async throws {
            let repo = try ScratchRepo()
            defer { repo.remove() }
            try repo.git("remote", "add", "review", "https://github.com/org/repo.git")
            let (store, cleanup) = await openedTestStore(repo)
            defer { cleanup() }
            store.enterHostedReview(services: makeServices(client: SessionReviewClient()))
            let session = try #require(store.hostedReview)
            session.selectProject(try #require(session.projects.first))
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            session.summary = "Review text"
            try #require(session.canPrepareSubmission)

            store.activeSheet = .rename("main")
            try #require(store.activeSheet == .rename("main"))
            session.beginRequestLink()
            session.prepareSubmission()
            session.summary = "Overwritten"
            #expect(session.requestLink == nil)
            #expect(session.confirmation == nil)
            #expect(!session.canEdit)
            #expect(session.summary == "Review text")

            store.activeSheet = nil
            session.beginRequestLink()
            try #require(session.requestLink != nil)
            let attempted = BranchSheet.merge("topic")
            store.activeSheet = attempted
            #expect(store.activeSheet == nil)
            #expect(session.requestLink != nil)
            #expect(store.lastError == RemoteWording.sheetNotShown(attempted))
            session.cancelRequestLink()
        }

        @Test(.leavesTheRealDefaultsAlone) func realRepositoryEnterAndDonePreserveLocalWork() async throws {
            let repo = try ScratchRepo()
            defer { repo.remove() }
            try repo.write("untracked.swift", "let local = 1\n")
            try repo.git("remote", "add", "origin", "https://github.com/org/repo.git")
            let before = try repo.git("status", "--porcelain=v1")
            let indexBefore = try repo.git("ls-files", "--stage")
            #expect(before == "?? untracked.swift\n")
            let (store, _, cleanup) = makeTestStore()
            defer { cleanup() }
            defer { store.close() }
            await open(store, repo.url)
            store.select("untracked.swift", staged: false)
            store.draft.subject = "Local commit text"
            let client = SessionReviewClient()
            try #require(store.canEnterHostedReview)
            store.enterHostedReview(services: makeServices(client: client))
            let session = try #require(store.hostedReview)
            session.selectProject(try #require(session.projects.first))
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            #expect(session.snapshot?.request.number == 1)

            session.beginRequestLink()
            try #require(session.requestLink != nil)
            store.leaveHostedReview()
            #expect(store.hostedReview === session)
            store.close()
            #expect(!store.isClosed)
            session.cancelRequestLink()
            store.leaveHostedReview()
            #expect(store.hostedReview == nil)
            #expect(store.selection == .workingCopy)
            #expect(store.selectedPath == "untracked.swift")
            #expect(store.draft.subject == "Local commit text")
            #expect(try repo.git("status", "--porcelain=v1") == before)
            #expect(try repo.git("ls-files", "--stage") == indexBefore)
        }

        @Test(.leavesTheRealDefaultsAlone) func windowAndRepositoryReplacementWaitForHostedWriteOutcome() async throws {
            let repo = try ScratchRepo("original")
            defer { repo.remove() }
            let replacement = try ScratchRepo("replacement")
            defer { replacement.remove() }
            let (store, _, cleanup) = makeTestStore()
            defer { cleanup() }
            defer { store.close() }
            store.open(repo.url)
            await waitUntilIdle(store)
            let initialRoot = try #require(store.root)
            let client = SessionReviewClient()
            let block = SessionReadBlock()
            await client.holdSubmission(at: block)
            let session = try makeSession(client: client)
            store.hostedReview = session
            session.isDraftEditorOpen = true
            store.leaveHostedReview()
            store.openInPlace(replacement.url)
            #expect(store.root == initialRoot)
            store.close()
            #expect(store.hostedReview === session)
            #expect(!store.isClosed)
            #expect(session.issue == .draftEditorOpen)
            session.isDraftEditorOpen = false
            await session.readTask?.value
            session.selectRequest(1)
            await session.readTask?.value
            session.beginThreadReply(to: try #require(session.snapshot?.threadActions["17"]))
            let reply = try #require(session.threadReply)
            store.leaveHostedReview()
            store.openInPlace(replacement.url)
            store.close()
            #expect(store.root == initialRoot)
            #expect(store.hostedReview === session)
            #expect(!store.isClosed)
            #expect(session.issue == .replyEditorOpen)
            session.cancelThreadReply(reply)
            let project = try #require(session.project)
            let account = try #require(session.connection)
            let scope = HostedDraftScope(project: project, accountID: account.identity.id, number: 1)
            session.setSummaryUnsettled(true, for: scope)
            store.leaveHostedReview()
            store.openInPlace(replacement.url)
            store.close()
            #expect(store.root == initialRoot)
            #expect(store.hostedReview === session)
            #expect(!store.isClosed)
            #expect(session.issue == .unsettledSummary)
            session.setSummaryUnsettled(false, for: scope)

            session.verdict = .approve
            session.prepareSubmission()
            let write = try #require(session.confirmSubmission())
            await block.waitUntilStarted()

            store.leaveHostedReview()
            store.openInPlace(replacement.url)
            #expect(store.root == initialRoot)
            store.close()
            #expect(store.hostedReview === session)
            #expect(!store.isClosed)
            #expect(session.issue == .busy)

            await block.release()
            await write.value
            #expect(session.submission?.verdictApplied == true)
            store.openInPlace(replacement.url)
            await waitUntilIdle(store)
            #expect(store.root?.lastPathComponent == "replacement")
            store.close()
            #expect(store.isClosed)
            #expect(store.hostedReview == nil)
        }
    #endif

    private func makeServices(client: SessionReviewClient, provider: HostedProvider = .gitHub) -> HostedReviewServices {
        let base = provider == .gitHub ? HostedRemote.gitHubBase : HostedRemote.gitLabBase
        let account = HostedConnection(provider: provider, baseURL: base, identity: SessionReviewClient.account)
        return HostedReviewServices(connections: { [account] }, makeClient: { _ in client },
                                    drafts: HostedDraftStore(directory: scratch.url))
    }

    private func makeSession(
        client: SessionReviewClient, provider: HostedProvider = .gitHub, services: HostedReviewServices? = nil
    ) throws -> HostedReviewSession {
        let host = provider == .gitHub ? "github.com" : "gitlab.com"
        let session = HostedReviewSession(
            remotes: [Remote(name: "origin", fetchURL: "https://\(host)/org/repo.git", pushURL: nil)],
            services: services ?? makeServices(client: client, provider: provider))
        session.selectProject(try #require(session.projects.first))
        return session
    }
}

private final class SessionScratchDirectory {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    deinit { try? FileManager.default.removeItem(at: url) }
}

private actor SessionReadBlock {
    private var started = false
    private var open = false
    private var waitingForStart: CheckedContinuation<Void, Never>?
    private var waitingForRelease: CheckedContinuation<Void, Never>?

    func hold() async {
        started = true
        waitingForStart?.resume()
        if !open { await withCheckedContinuation { waitingForRelease = $0 } }
    }

    func waitUntilStarted() async {
        if !started { await withCheckedContinuation { waitingForStart = $0 } }
    }

    func release() {
        open = true
        waitingForRelease?.resume()
    }
}

private actor SessionReviewClient: HostedReviewClient {
    struct Submission: Sendable {
        let drafts: [HostedDraft]
        let summary: String
        let verdict: HostedVerdict
    }

    static let account = HostedIdentity(id: "1", username: "reviewer")
    private let provider: HostedProvider
    private var head = "first"
    private var blockedNumber: Int?
    private var readBlock: SessionReadBlock?
    private var rosterBlock: SessionReadBlock?
    private var writeBlock: SessionReadBlock?
    private var submissionError: HostedReviewError?
    private var partialApproval = false
    private var uncertainPublication = false
    private var nextSnapshotFails = false
    private var pending: [HostedDraft] = []
    private var openNumbers = [1, 2]
    private var supportsSummary = true
    private var draftSaveError: HostedReviewError?
    private var threadWriteError: HostedReviewError?
    private var threadWriteBlock: SessionReadBlock?
    private var threadRoot = 17
    private var threadResolved = false
    private var threadRequestOpen = true
    private var activeAccount = SessionReviewClient.account
    private var identityIsOffline = false
    private(set) var offlineIdentityChecks = 0
    private(set) var threadWrites: [HostedThreadOperation] = []
    private(set) var submissions: [Submission] = []

    init(provider: HostedProvider = .gitHub) { self.provider = provider }
    func advance() { head = "second" }
    func hold(number: Int, at block: SessionReadBlock) { blockedNumber = number; readBlock = block }
    func holdFirstRoster(at block: SessionReadBlock) { rosterBlock = block }
    func holdSubmission(at block: SessionReadBlock) { writeBlock = block }
    func failSubmission(_ error: HostedReviewError) { submissionError = error }
    func setPartialApproval() { partialApproval = true }
    func setUncertainPublication() { uncertainPublication = true }
    func failNextSnapshot() { nextSnapshotFails = true }
    func setPending(_ drafts: [HostedDraft]) { pending = drafts }
    func setOpenRequests(_ numbers: [Int]) { openNumbers = numbers }
    func setSupportsSummary(_ value: Bool) { supportsSummary = value }
    func failDraftSave(_ error: HostedReviewError) { draftSaveError = error }

    func completeThreadWrite(with error: HostedReviewError) { threadWriteError = error }
    func holdThreadWrite(at block: SessionReadBlock) { threadWriteBlock = block }
    func changeThreadRoot() { threadRoot += 1 }
    func setThreadResolved(_ value: Bool) { threadResolved = value }
    func setThreadRequestClosed() { threadRequestOpen = false }
    func changeAccount() { activeAccount = HostedIdentity(id: "other", username: "other") }

    func setIdentityOffline(_ offline: Bool) { identityIsOffline = offline }
    func identity() async throws -> HostedIdentity {
        if identityIsOffline {
            offlineIdentityChecks += 1
            throw HostedReviewError.transport
        }
        return activeAccount
    }

    func pendingDrafts(in project: HostedProject, number: Int) async throws -> [HostedDraft] { pending }

    func openRequests(in project: HostedProject) async throws -> [HostedRequest] {
        if let rosterBlock {
            self.rosterBlock = nil
            await rosterBlock.hold()
        }
        return openNumbers.map { request($0, in: project) }
    }

    func snapshot(in project: HostedProject, number: Int) async throws -> HostedReviewSnapshot {
        if number == blockedNumber, let block = readBlock {
            blockedNumber = nil
            readBlock = nil
            await block.hold()
        }
        if nextSnapshotFails {
            nextSnapshotFails = false
            throw HostedReviewError.transport
        }
        return HostedReviewSnapshot(request: request(number, in: project),
            revision: HostedRevision(base: "base", head: head, start: provider == .gitLab ? "start" : nil),
            files: ["é.swift", "e\u{301}.swift"].map {
                HostedFile(oldPath: $0, newPath: $0, kind: .modified, patch: "@@ -1 +1 @@\n-old\n+new")
            } + [
                HostedFile(oldPath: nil, newPath: "Added.swift", kind: .added, patch: "@@ -0,0 +1 @@\n+new"),
                HostedFile(oldPath: "Deleted.swift", newPath: nil, kind: .deleted, patch: "@@ -1 +0,0 @@\n-old")
            ], discussions: [], verdicts: [.comment, .approve], filesIncomplete: false, supportsSummary: supportsSummary,
            threadActions: ["17": HostedThreadActions(
                target: .init(project: project, number: number, id: .gitHub(rootCommentID: threadRoot)),
                resolution: .init(gitHubThreadID: "graph-thread", isResolved: threadResolved,
                                  canResolve: !threadResolved, canReopen: threadResolved)),
                "25": HostedThreadActions(
                    target: .init(project: project, number: number, id: .gitHub(rootCommentID: 25)),
                    resolution: nil)])
    }

    func mutateThread(_ operation: HostedThreadOperation, on actions: HostedThreadActions, accountID: String) async throws {
        threadWrites.append(operation)
        if let block = threadWriteBlock {
            threadWriteBlock = nil
            await block.hold()
        }
        if let error = threadWriteError {
            threadWriteError = nil
            throw error
        }
        if case let .setResolved(value) = operation { threadResolved = value }
    }

    func saveDraft(in project: HostedProject, number: Int, draft: HostedDraft,
                   replacing original: HostedDraft?) async throws -> HostedDraft {
        if let draftSaveError { throw draftSaveError }
        return draft
    }

    func submit(in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft],
                summary: String, verdict: HostedVerdict) async throws -> HostedSubmission {
        submissions.append(Submission(drafts: drafts, summary: summary, verdict: verdict))
        await writeBlock?.hold()
        if let submissionError { throw submissionError }
        if uncertainPublication {
            pending = []
            return HostedSubmission(feedbackPublished: true, verdictApplied: false, requiresReconciliation: true)
        }
        if partialApproval {
            partialApproval = false
            return HostedSubmission(feedbackPublished: true, verdictApplied: false, canRetryApproval: true)
        }
        return HostedSubmission(feedbackPublished: !summary.isEmpty, verdictApplied: true)
    }

    private func request(_ number: Int, in project: HostedProject) -> HostedRequest {
        HostedRequest(number: number, title: "Review \(number)", author: "author", sourceBranch: "feature",
                      targetBranch: "main", isDraft: false, isOpen: threadRequestOpen, webURL: project.baseURL)
    }
}
