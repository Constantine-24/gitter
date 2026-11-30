import AppKit
import GitCore
import SwiftUI
import Testing

@testable import Gitter

@MainActor @Suite(.serialized, .leavesTheRealDefaultsAlone, .timeLimit(.minutes(10)))
struct HostedThreadViewTests {
    @Test func outsideDiffActionsAndReadOnlyFallbackAreAccessible() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let window = fixture.window

        let review = window.contentView
        let readOnly = try #require(fixture.session.inlineFeedback.requestThreads.first)
        let browserURL = try #require(fixture.session.snapshot?.request.webURL)
        window.contentView = NSHostingView(rootView: HostedDiscussionCard(thread: readOnly,
            session: fixture.session, browserURL: browserURL))
        #expect(element("Reply", in: window) == nil)
        #expect(element("Resolve", in: window) == nil)
        #expect(element("Open in Browser", in: window) != nil)
        window.contentView = review
        try #require(press("Outside Current Diff", in: window, prefix: true))
        await Task.yield()
        try #require(element("Reply", in: window) != nil)
        #expect(element("Reopen", in: window) == nil)
        try #require(press("Resolve", in: window))
        try #require(await waitUntil("Reopen after confirmed resolution") {
            element("Reopen", in: window) != nil && !fixture.session.isWriting
        })
        try #require(press("Reopen", in: window))
        try #require(await waitUntil("Resolve after confirmed reopening") {
            element("Resolve", in: window) != nil && !fixture.session.isWriting
        })
        #expect(await fixture.client.writes == [
            .init(operation: .setResolved(true), target: .gitHub(rootCommentID: 17)),
            .init(operation: .setResolved(false), target: .gitHub(rootCommentID: 17))
        ])
    }

    @Test func focusedEditorRequiresAnExplicitPostAndSendsExactMarkdown() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let window = fixture.window
        window.appearance = NSAppearance(named: .darkAqua)
        try #require(press("Outside Current Diff", in: window, prefix: true))
        await Task.yield()
        try #require(press("Reply", in: window))
        try #require(fixture.session.threadReply != nil)
        try #require(await waitUntil("the reply editor gaining focus") {
            window.attachedSheet?.firstResponder is HostedFeedbackTextView
        })
        let sheet = try #require(window.attachedSheet)
        let editor = try #require(sheet.firstResponder as? HostedFeedbackTextView)
        #expect(editor.accessibilityLabel() == "Discussion Reply")
        #expect(fixture.session.hasOpenEditor)
        #expect(!fixture.session.canChangeTarget)
        #expect(element("Post Reply", in: sheet)?.isAccessibilityEnabled?() == false)
        #expect(await fixture.client.writes.isEmpty)

        editor.insertText("Exact reply", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        editor.format(.bold)
        fixture.store.leaveHostedReview()
        #expect(fixture.store.hostedReview === fixture.session)
        #expect(editor.string == "Exact reply")
        try #require(await waitUntil("the populated composer enabling Post Reply") {
            element("Post Reply", in: sheet)?.isAccessibilityEnabled?() == true
        })
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(!sheet.performKeyEquivalent(with: enter))
        #expect(await fixture.client.writes.isEmpty)
        try #require(press("Post Reply", in: sheet))
        try #require(await waitUntil("the confirmed reply closing the composer") {
            window.attachedSheet == nil && fixture.session.threadOutcome == .replyPosted && !fixture.session.isWriting
        })
        let writes = await fixture.client.writes
        #expect(writes == [.init(operation: .reply("**Exact reply**"), target: .gitHub(rootCommentID: 17))])
    }

    @Test func busyAndRefusedReplyKeepTheEditorUntilExplicitDiscard() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let window = fixture.window
        try #require(press("Outside Current Diff", in: window, prefix: true))
        await Task.yield()
        try #require(press("Reply", in: window))
        try #require(fixture.session.threadReply != nil)
        try #require(await waitUntil("the reply editor gaining focus") {
            window.attachedSheet?.firstResponder is HostedFeedbackTextView
        })
        let sheet = try #require(window.attachedSheet)
        let editor = try #require(sheet.firstResponder as? HostedFeedbackTextView)
        editor.insertText("Keep this edit", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        editor.format(.italic)
        await fixture.client.holdRefusedWrite()
        defer { await fixture.client.releaseWrite() }
        try #require(await waitUntil("Post Reply enabling") {
            element("Post Reply", in: sheet)?.isAccessibilityEnabled?() == true
        })
        try #require(press("Post Reply", in: sheet))
        try #require(await waitUntil("the provider write disabling Cancel and Post Reply") {
            fixture.session.isWriting
                && element("Cancel", in: sheet)?.isAccessibilityEnabled?() == false
                && element("Post Reply", in: sheet)?.isAccessibilityEnabled?() == false
        })
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        sheet.sendEvent(escape)
        #expect(fixture.session.hasOpenEditor)
        #expect(window.attachedSheet === sheet)
        await fixture.client.releaseWrite()

        try #require(await waitUntil("the provider refusal returning to the original editor") {
            fixture.session.presentedIssue == .review(.permissionDenied)
                && element("Cancel", in: sheet)?.isAccessibilityEnabled?() == true
        })
        #expect(window.attachedSheet === sheet)
        #expect(fixture.session.hasOpenEditor)
        #expect(editor.string == "Keep this edit")
        #expect(await fixture.client.writes == [.init(operation: .reply("*Keep this edit*"), target: .gitHub(rootCommentID: 17))])

        try #require(sheet.makeFirstResponder(editor))
        try #require(sheet.firstResponder === editor)
        sheet.sendEvent(escape)
        await Task.yield()
        try #require(fixture.session.hasOpenEditor && window.attachedSheet === sheet)
        try #require(await waitUntil("the unsent reply discard confirmation appearing") {
            sheet.attachedSheet != nil
        })
        let confirmation = try #require(sheet.attachedSheet)
        #expect(fixture.session.hasOpenEditor)
        #expect(confirmation.defaultButtonCell?.title != "Discard Reply")
        let safe = try #require(nativeButton("Keep Editing", in: confirmation.contentView))
        safe.performClick(nil)
        try #require(await waitUntil("the confirmation closing after Keep Editing") {
            sheet.attachedSheet == nil
        })
        #expect(editor.string == "Keep this edit")
        try #require(press("Cancel", in: sheet))
        try #require(await waitUntil("the discard confirmation reopening") { sheet.attachedSheet != nil })
        let discard = try #require(nativeButton("Discard Reply", in: sheet.attachedSheet?.contentView))
        discard.performClick(nil)
        try #require(await waitUntil("the composer closing after explicit discard") {
            window.attachedSheet == nil && !fixture.session.hasOpenEditor
        })
    }

    @Test func escapeFromUnserializableRichTextOffersToKeepTheEdit() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let window = fixture.window
        try #require(press("Outside Current Diff", in: window, prefix: true))
        await Task.yield()
        try #require(press("Reply", in: window))
        try #require(await waitUntil("the fresh reply editor gaining focus") {
            window.attachedSheet?.firstResponder is HostedFeedbackTextView
        })
        let sheet = try #require(window.attachedSheet)
        let editor = try #require(sheet.firstResponder as? HostedFeedbackTextView)
        try #require(editor.string.isEmpty)
        editor.format(.bold)
        editor.insertText("@reviewer", replacementRange: editor.selectedRange())
        let edit = NSAttributedString(attributedString: editor.attributedString())
        try #require(edit.string == "@reviewer")
        let font = try #require(edit.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        try #require(await waitUntil("the editor rejecting Markdown serialization") {
            element("Discard Unsaved Edit…", in: sheet) != nil
        })
        #expect(element("Post Reply", in: sheet)?.isAccessibilityEnabled?() == false)
        try #require(sheet.firstResponder === editor)

        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        sheet.sendEvent(escape)
        try #require(await waitUntil("Escape opening discard confirmation or closing the editor") {
            sheet.attachedSheet != nil || !fixture.session.hasOpenEditor
        })
        let confirmation = try #require(sheet.attachedSheet)
        let safe = try #require(nativeButton("Keep Editing", in: confirmation.contentView))
        safe.performClick(nil)
        try #require(await waitUntil("Keep Editing closing the confirmation") { sheet.attachedSheet == nil })
        #expect(window.attachedSheet === sheet)
        #expect(fixture.session.hasOpenEditor)
        #expect(editor.attributedString().isEqual(to: edit))
        #expect(element("Discard Unsaved Edit…", in: sheet) != nil)
        #expect(element("Post Reply", in: sheet)?.isAccessibilityEnabled?() == false)
        #expect(await fixture.client.writes.isEmpty)
    }

    @Test func eachRecoveryCopyIsAvailableWithoutAProviderSnapshot() async throws {
        let originals = ["**First** e\u{301}\n", "Second `copy`"]
        let fixture = try await Fixture(recoveryBodies: originals)
        defer { fixture.close() }
        let window = fixture.window
        #expect(fixture.session.snapshot == nil)
        #expect(fixture.session.needsReconciliation)
        try #require(element("Reply Copies for Recovery", in: window) != nil)
        #expect(element("I Checked the Outcome", in: window)?.isAccessibilityEnabled?() == false)
        #expect(element("Open in Browser", in: window) != nil)

        let pasteboard = NSPasteboard(name: .init("GitterHostedThreadViewTests.\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        window.contentView = NSHostingView(rootView: VStack(alignment: .leading) {
            HostedReviewThreadResults(session: fixture.session, browserURL: nil, copy: {
                Clipboard.copy($0, to: pasteboard)
            })
        })
        try #require(press("Reply Copies for Recovery", in: window))
        await Task.yield()
        let buttons = elements("Copy Reply", in: window)
        try #require(buttons.count == originals.count)
        for (button, expected) in zip(buttons, originals) {
            try #require(button.accessibilityPerformPress?() == true)
            #expect(pasteboard.string(forType: .string)?.utf8.elementsEqual(expected.utf8) == true)
        }
        #expect(fixture.session.replyRecoveries.map(\.body) == originals)
        #expect(await fixture.client.writes.isEmpty)
    }

    @Test(arguments: [false, true]) func recoveryPromptIdentifiesTheResolutionAttemptWithoutASnapshot(desired: Bool) async throws {
        let fixture = try await Fixture(resolutionDesired: desired)
        defer { fixture.close() }
        #expect(fixture.session.snapshot == nil)
        #expect(fixture.session.needsReconciliation)
        let label = desired ? "Discussion 17 · Resolve attempted" : "Discussion 17 · Reopen attempted"
        #expect(!elements(label, in: fixture.window, roles: [.staticText]).isEmpty)
        #expect(element("Open in Browser", in: fixture.window) != nil)
        #expect(element("I Checked the Outcome", in: fixture.window)?.isAccessibilityEnabled?() == false)
        #expect(await fixture.client.writes.isEmpty)
    }

    @Test func discardingTheSecondAcknowledgedRecoveryLeavesTheFirstExactCopy() async throws {
        let originals = ["**First** e\u{301}\n", "Second `copy`"]
        let fixture = try await Fixture(recoveryBodies: originals, recoveriesAcknowledged: true)
        defer { fixture.close() }
        let window = fixture.window
        #expect(fixture.session.snapshot == nil)
        #expect(!fixture.session.needsReconciliation)
        let copies = fixture.session.replyRecoveries
        try #require(copies.count == 2)
        try #require(press("Reply Copies for Recovery", in: window))
        await Task.yield()

        let actions = elements("Discard Copy…", in: window)
        try #require(actions.count == 2)
        try #require(actions[1].accessibilityPerformPress?() == true)
        try #require(await waitUntil("the second copy's discard confirmation opening") {
            window.attachedSheet != nil
        })
        let cancel = try #require(nativeButton("Cancel", in: window.attachedSheet?.contentView))
        cancel.performClick(nil)
        try #require(await waitUntil("Cancel closing the discard confirmation") { window.attachedSheet == nil })
        #expect(fixture.session.replyRecoveries == copies)

        let activeActions = elements("Discard Copy…", in: window)
        try #require(activeActions.count == 2)
        try #require(activeActions[1].accessibilityPerformPress?() == true)
        try #require(await waitUntil("the second copy's discard confirmation reopening") {
            window.attachedSheet != nil
        })
        let discard = try #require(nativeButton("Discard Copy", in: window.attachedSheet?.contentView))
        discard.performClick(nil)
        try #require(await waitUntil("the confirmed discard removing a copy") {
            fixture.session.replyRecoveries.count < copies.count
        })
        try #require(fixture.session.replyRecoveries.count == 1)
        let remaining = try #require(fixture.session.replyRecoveries.first)
        #expect(remaining.id == copies[0].id)
        #expect(remaining.target == copies[0].target)
        #expect(remaining.body.utf8.elementsEqual(originals[0].utf8))
        #expect(await fixture.client.writes.isEmpty)
    }

    private func elements(
        _ name: String, in window: NSWindow, prefix: Bool = false,
        roles: Set<NSAccessibility.Role> = [.button, .link, .disclosureTriangle]
    ) -> [AnyObject] {
        window.contentView?.layoutSubtreeIfNeeded()
        func visit(_ root: Any) -> [AnyObject] {
            let node = root as AnyObject
            var matches: [AnyObject] = []
            if let role = node.accessibilityRole?(), roles.contains(role) {
                var titles = [node.accessibilityLabel?(), node.accessibilityTitle?()].compactMap { $0 }
                if role == .staticText {
                    let textValue: (() -> String?)? = node.accessibilityValue
                    if let value = textValue?() { titles.append(value) }
                }
                if titles.contains(where: { prefix ? $0.hasPrefix(name) : $0 == name }) { matches.append(node) }
            }
            return matches + (node.accessibilityChildren?() ?? []).flatMap(visit)
        }
        return window.contentView.map(visit) ?? []
    }

    private func element(_ name: String, in window: NSWindow, prefix: Bool = false) -> AnyObject? {
        elements(name, in: window, prefix: prefix).first
    }

    private func press(_ name: String, in window: NSWindow, prefix: Bool = false) -> Bool {
        element(name, in: window, prefix: prefix)?.accessibilityPerformPress?() == true
    }

    private func nativeButton(_ title: String, in view: NSView?) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view?.subviews.lazy.compactMap { nativeButton(title, in: $0) }.first
    }

    @MainActor private final class Fixture {
        let client = Client()
        let session: HostedReviewSession
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_200, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: true)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store: RepositoryStore
        private let cleanup: () -> Void

        init(recoveryBodies: [String] = [], recoveriesAcknowledged: Bool = false, resolutionDesired: Bool? = nil) async throws {
            let (store, _, cleanup) = makeTestStore()
            self.store = store
            self.cleanup = cleanup
            let base = HostedRemote.gitHubBase
            let account = HostedConnection(provider: .gitHub, baseURL: base, identity: Client.account)
            let services = HostedReviewServices(connections: { [account] }, makeClient: { [client] _ in client },
                                                drafts: HostedDraftStore(directory: directory))
            session = HostedReviewSession(
                remotes: [Remote(name: "origin", fetchURL: "https://github.com/org/repo.git", pushURL: nil)],
                services: services)
            let project = try #require(session.projects.first)
            session.selectProject(project)
            await session.readTask?.value
            if !recoveryBodies.isEmpty || resolutionDesired != nil {
                let scope = HostedDraftScope(project: project, accountID: Client.account.id, number: 1)
                let copies = recoveryBodies.enumerated().map { index, body in
                    HostedReplyRecovery(id: UUID(), target: .init(project: project, number: 1, id: .gitHub(rootCommentID: 17 + index)),
                                        body: body)
                }
                let attempt = resolutionDesired.map { desired in
                    HostedResolutionAttempt(id: UUID(),
                        target: .init(project: project, number: 1, id: .gitHub(rootCommentID: 17)), desired: desired)
                }
                let uncertainty = recoveriesAcknowledged ? nil : (attempt?.id ?? copies.last?.id)
                let record = HostedDraftRecord(uncertainty: uncertainty,
                    replyRecoveries: copies.isEmpty ? nil : copies, resolutionAttempt: attempt)
                try services.drafts.save(record, for: scope)
                await client.failNextSnapshot()
            }
            session.selectRequest(1)
            await session.readTask?.value
            store.hostedReview = session
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            window.animationBehavior = .none
            window.alphaValue = 0
            window.contentView = NSHostingView(rootView: HostedReviewView(session: session, bannerHeight: 0).environment(store))
            window.makeKeyAndOrderFront(nil)
        }

        func close() {
            window.close()
            cleanup()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private actor Client: HostedReviewClient {
        struct Write: Equatable {
            let operation: HostedThreadOperation
            let target: HostedThreadTarget.ID
        }

        static let account = HostedIdentity(id: "1", username: "reviewer")
        private let revision = HostedRevision(base: "base", head: "head", start: nil)
        private var resolved = false
        private var nextSnapshotFails = false
        private var refusesWrite = false
        private var holdsWrite = false
        private var heldWrite: CheckedContinuation<Void, Never>?
        private(set) var writes: [Write] = []

        func identity() async throws -> HostedIdentity { Self.account }
        func openRequests(in project: HostedProject) async throws -> [HostedRequest] { [request(in: project)] }
        func failNextSnapshot() { nextSnapshotFails = true }
        func holdRefusedWrite() {
            refusesWrite = true
            holdsWrite = true
        }
        func releaseWrite() {
            holdsWrite = false
            heldWrite?.resume()
            heldWrite = nil
        }

        func snapshot(in project: HostedProject, number: Int) async throws -> HostedReviewSnapshot {
            if nextSnapshotFails {
                nextSnapshotFails = false
                throw HostedReviewError.transport
            }
            let notes = [
                HostedDiscussion(id: "17", author: "Fixture", body: "Outside-diff discussion",
                                 anchor: .init(oldPath: "Missing.swift", newPath: "Missing.swift", oldLine: nil, newLine: 100),
                                 revision: revision, isOutdated: false),
                HostedDiscussion(id: "25", author: "Read-only reviewer", body: "Read-only request discussion",
                                 anchor: nil, revision: nil, isOutdated: false)
            ]
            let actions = HostedThreadActions(target: .init(project: project, number: number, id: .gitHub(rootCommentID: 17)),
                resolution: .init(gitHubThreadID: "fixture-thread", isResolved: resolved, canResolve: !resolved, canReopen: resolved))
            return HostedReviewSnapshot(request: request(in: project), revision: revision, files: [], discussions: notes,
                verdicts: [.comment], filesIncomplete: false, supportsSummary: false, threadActions: ["17": actions])
        }

        func mutateThread(_ operation: HostedThreadOperation, on actions: HostedThreadActions, accountID: String) async throws {
            writes.append(.init(operation: operation, target: actions.target.id))
            if holdsWrite { await withCheckedContinuation { heldWrite = $0 } }
            if refusesWrite { throw HostedReviewError.permissionDenied }
            if case .setResolved(let value) = operation { resolved = value }
        }

        func submit(in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft], summary: String,
                    verdict: HostedVerdict) async throws -> HostedSubmission {
            throw HostedReviewError.unsupported
        }

        private func request(in project: HostedProject) -> HostedRequest {
            HostedRequest(number: 1, title: "Fixture review", author: "Fixture", sourceBranch: "feature",
                          targetBranch: "main", isDraft: false, isOpen: true, webURL: project.baseURL)
        }
    }
}
