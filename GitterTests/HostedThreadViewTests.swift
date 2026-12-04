import AppKit
import GitCore
import SwiftUI
import Testing

@testable import Gitter

@MainActor @Suite(.serialized, .leavesTheRealDefaultsAlone, .timeLimit(.minutes(10)))
struct HostedThreadViewTests {
    @Test func clickingTheSelectedLeafOpensDiff() async throws {
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: Client(supportsSummary: true))
        defer { fixture.close() }
        let window = fixture.window
        let selected = try #require(fixture.session.selectedPath)
        try #require(press("Review", in: window))
        _ = try #require(element("Review and Post…", in: window))
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows == 2 }))
        try #require(rail.selectedRow >= 0)
        try clickRow(rail.selectedRow, in: rail, window: window)
        await Task.yield()
        #expect(element("Review and Post…", in: window) == nil)
        #expect(fixture.session.selectedPath == selected)
    }

    @Test func aFolderToggleKeepsReviewAndTheSelectedFile() async throws {
        let paths = ["left/policy.swift", "right/policy.swift"]
        let client = Client(supportsSummary: true, filePaths: paths)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows == 4 }))
        try #require(press("Review", in: window))
        let secondFolder = try #require(rail.rowView(atRow: 2, makeIfNecessary: false))
        let disclosure = try #require(accessibilityDescendants(of: secondFolder).first {
            $0.accessibilityRole?() == .disclosureTriangle
        })
        try click(disclosure, in: window)
        try #require(await waitUntil("the native folder collapsing") { rail.numberOfRows == 3 })
        try #require(element("Review and Post…", in: window) != nil)
        #expect(fixture.session.selectedPath == Data(paths[0].utf8))
    }

    @Test func activatingASameNamedLeafUsesItsFullPath() async throws {
        let paths = ["left/policy.swift", "right/policy.swift"]
        let client = Client(supportsSummary: true, filePaths: paths)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows == 4 }))
        try #require(press("Review", in: window))
        try #require(fixture.session.selectedPath == Data(paths[0].utf8))
        let revealed = try #require(rail.rowView(atRow: 3, makeIfNecessary: false))
        let leaf = try #require(accessibilityDescendants(of: revealed).first { $0.accessibilityLabel?() == paths[1] })
        try #require(leaf.accessibilityPerformPress?() == true)
        await Task.yield()
        #expect(fixture.session.selectedPath == Data(paths[1].utf8))
        #expect(element("Review and Post…", in: window) == nil)
    }

    @Test func returnActivatesTheSelectedLeafAfterProgrammaticSelection() async throws {
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: Client(supportsSummary: true))
        defer { fixture.close() }
        let window = fixture.window
        try #require(press("Review", in: window))
        fixture.session.selectPath(Data("Rules.swift".utf8))
        fixture.session.refresh()
        await fixture.session.readTask?.value
        await Task.yield()
        try #require(element("Review and Post…", in: window) != nil)
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows == 2 }))
        try #require(window.makeFirstResponder(rail) && window.firstResponder === rail)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(key)
        await Task.yield()
        #expect(element("Review and Post…", in: window) == nil)
        #expect(fixture.session.selectedPath == Data("Rules.swift".utf8))
    }

    @Test func movingAStaleDraftOpensDiffAndSavesOnlyAfterChoosingALine() async throws {
        let provider = DebugHostedReviewFixture()
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let window = fixture.window
        await provider.advanceRevision()
        fixture.session.refresh()
        await fixture.session.readTask?.value
        let before = try #require(fixture.session.drafts.first)
        try #require(press("Review", in: window))
        try #require(press("Outside Current Diff", in: window, prefix: true))
        try #require(press("Move to Current Diff…", in: window))
        await Task.yield()
        let instruction = elements("Choose a comment button on the line where this draft should move.",
            in: window, roles: [.staticText])
        try #require(!instruction.isEmpty)
        #expect(element("Move to Current Diff…", in: window) == nil)
        #expect(fixture.session.drafts.first == before)
        try #require(press("Comment on new line 60", in: window))
        #expect(fixture.session.drafts.first == before)
        #expect(await provider.mutations.isEmpty)
        try #require(await waitUntil("the editor attaching for the explicitly chosen line") { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: sheet.contentView))
        try #require(editor.string == before.body)
        try #require(press("Save Draft", in: sheet))
        try #require(await waitUntil("the explicit reanchor save finishing") { !fixture.session.isDraftEditorOpen })
        let expected = HostedLineAnchor(oldPath: DebugHostedReviewFixture.policy, newPath: DebugHostedReviewFixture.policy,
            oldLine: 60, newLine: 60)
        #expect(await provider.mutations == [.save(.init(id: before.id, body: before.body, anchor: expected,
            revision: fixture.session.snapshot?.revision))])
    }

    @Test func railAnnouncesDistinctCurrentFeedbackCounts() async throws {
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: DebugHostedReviewFixture())
        defer { fixture.close() }
        let window = fixture.window
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows > 1 }))
        let selected = try #require(rail.rowView(atRow: rail.selectedRow, makeIfNecessary: false))
        let candidates = accessibilityDescendants(of: selected)
        let cues = candidates.filter { $0.accessibilityLabel?() == DebugHostedReviewFixture.policy }
        let values = cues.compactMap { node in
            let value: (() -> String?)? = node.accessibilityValue
            return value?()
        }
        #expect(values.contains { $0.contains("1 unresolved discussion") &&
            $0.contains("1 discussion with unknown status") && $0.contains("2 drafts") })
    }

    @Test(.timeLimit(.minutes(1))) func theSecondSameLineReplyRecoversKeyboardFocusAfterRefresh() async throws {
        let provider = DebugHostedReviewFixture()
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let window = fixture.window
        let marker = HostedReviewWording.inlineFeedbackLabel(isExpanded: false, oldLine: nil, newLine: 78)
        try #require(press(marker, in: window))
        let replies = elements("Reply", in: window)
        try #require(replies.count == 2)
        try focus(try #require(replies.last))
        try click(try #require(element("Review", in: window)), in: window)
        let actions = try #require(fixture.session.snapshot?.threadActions["2"])
        try await provider.mutateThread(.reply("A refreshed fixture note."), on: actions,
            accountID: DebugHostedReviewFixture.account.id)
        fixture.session.refresh()
        await fixture.session.readTask?.value
        try #require(press("Diff", in: window))
        try #require(await waitUntil("a Reply regaining native keyboard focus") {
            elements("Reply", in: window).contains { $0.isAccessibilityFocused?() == true }
        })
        let restored = elements("Reply", in: window)
        try #require(restored.count == 2)
        #expect(restored[0].isAccessibilityFocused?() != true)
        #expect(restored[1].isAccessibilityFocused?() == true)

        try #require(press("Review", in: window))
        await provider.advanceRevision()
        fixture.session.refresh()
        await fixture.session.readTask?.value
        try #require(press("Diff", in: window))
        try #require(await waitUntil("fallback focus after a revision change") {
            element("Diff", in: window)?.isAccessibilityFocused?() == true
        })
        #expect(elements("Reply", in: window).isEmpty)
        let diff = try #require(diffScroll(in: window))
        #expect(abs(diff.contentView.bounds.minY - diff.contentView.documentRect.minY) < 10)
    }

    @Test(.timeLimit(.minutes(1))) func ordinaryDiffRowRecoversItsPositionAfterTheHiddenViewportMoves() async throws {
        let provider = DebugHostedReviewFixture()
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let window = fixture.window
        let diff = try #require(diffScroll(in: window))
        try focus(try #require(element("Comment on new line 60", in: window)))
        await Task.yield()
        try #require(press("Review", in: window))
        try #require(press("Diff", in: window))
        try #require(await waitUntil("the original code control regaining keyboard focus") {
            element("Comment on new line 60", in: window)?.isAccessibilityFocused?() == true
        })
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows > 1 }))
        try #require(window.makeFirstResponder(rail) && window.firstResponder === rail)
        let clip = diff.contentView
        let end = clip.isFlipped ? clip.documentRect.maxY - clip.bounds.height : clip.documentRect.minY
        let start = clip.isFlipped ? clip.documentRect.minY : clip.documentRect.maxY - clip.bounds.height
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: end))
        diff.reflectScrolledClipView(clip)
        try #require(await waitUntil("the lower diff lines appearing in the native scroll viewport") {
            guard let frame = element("Comment on new line 103", in: window)?.accessibilityFrame?() else { return false }
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            return clip.bounds.contains(clip.convert(point, from: nil))
        })
        window.contentView?.layoutSubtreeIfNeeded()
        let previous = clip.bounds.minY
        try #require(abs(previous - start) > 100)
        try #require(press("Review", in: window))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: start))
        diff.reflectScrolledClipView(clip)
        await Task.yield()
        try #require(abs(clip.bounds.minY - start) < 10)
        fixture.session.refresh()
        await fixture.session.readTask?.value
        try #require(press("Diff", in: window))
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(abs(clip.bounds.minY - previous) < 30)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func wideningPreservesTheFocusedReviewEditor(marked: Bool) async throws {
        let client = Client(supportsSummary: true, includesInlineThread: true)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        try openInlineThread(in: window)
        try focus(try #require(element("Reply", in: window)))
        await Task.yield()
        try #require(press("Review", in: window))
        try #require(press("Diff", in: window))
        try #require(await waitUntil("the original Reply regaining native focus") {
            element("Reply", in: window)?.isAccessibilityFocused?() == true
        })
        try #require(press("Review", in: window))
        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: window.contentView))
        try #require(await waitUntil("the visible Review editor accepting first responder") { editor.acceptsFirstResponder })
        try #require(window.makeFirstResponder(editor) && window.firstResponder === editor)
        if marked { editor.setMarkedText("保", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange()) }
        try #require(editor.hasMarkedText() == marked)
        let range = editor.markedRange()

        window.setContentSize(NSSize(width: 1_200, height: 760))
        try #require(await waitUntil("the two panes becoming visible") {
            element("Diff", in: window) == nil && element("Reply", in: window) != nil
        })
        await Task.yield()
        await Task.yield()
        #expect(window.firstResponder === editor)
        #expect(editor.markedRange() == range)
        #expect(element("Reply", in: window)?.isAccessibilityFocused?() != true)
    }

    @Test(.timeLimit(.minutes(1))) func replacedResolveDoesNotComeBackWithStaleFocus() async throws {
        let client = Client(supportsSummary: true, includesInlineThread: true)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        try openInlineThread(in: window)
        try focus(try #require(element("Resolve", in: window)))
        await Task.yield()
        try #require(press("Review", in: window))
        await client.setInlineResolved(true)
        fixture.session.refresh()
        await fixture.session.readTask?.value
        try #require(press("Diff", in: window))
        try #require(element("Reopen", in: window) != nil)
        #expect(element("Diff", in: window)?.isAccessibilityFocused?() == true)

        try #require(press("Review", in: window))
        await client.setInlineResolved(false)
        fixture.session.refresh()
        await fixture.session.readTask?.value
        try #require(press("Diff", in: window))
        try #require(element("Resolve", in: window) != nil)
        await Task.yield()
        await Task.yield()
        #expect(element("Diff", in: window)?.isAccessibilityFocused?() == true)
        #expect(element("Resolve", in: window)?.isAccessibilityFocused?() != true)
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["temporary", "rail", "header"])
    func refreshRestoresCommentOnlyWhileTheTemporaryResponderOwnsFocus(destination: String) async throws {
        let client = Client(supportsSummary: true, includesInlineThread: true)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        let comment = "Comment on new line 1"
        try focus(try #require(element(comment, in: window)))
        await Task.yield()
        await client.holdRead()
        defer { Task { await client.releaseRead() } }
        fixture.session.refresh()
        try #require(await waitUntil("the line comment control disappearing during the held provider read") {
            fixture.session.isReading && element(comment, in: window) == nil
        })
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows == 2 }))
        if destination == "rail" {
            try #require(window.firstResponder !== rail)
            try #require(window.makeFirstResponder(rail) && window.firstResponder === rail)
        }
        if destination == "header" {
            try focus(try #require(element("Open in Browser", in: window)))
        }
        await client.releaseRead()
        await fixture.session.readTask?.value
        try #require(element(comment, in: window) != nil)
        await settleFocus(in: window)
        if destination == "header" {
            #expect(element("Open in Browser", in: window)?.isAccessibilityFocused?() == true)
        }
        if destination == "rail" {
            #expect(window.firstResponder === rail)
        }
        #expect((element(comment, in: window)?.isAccessibilityFocused?() == true) == (destination == "temporary"))
    }

    @Test(.timeLimit(.minutes(1))) func leavingAnAvailableFeedbackMarkerDuringRefreshKeepsTheRailFocused() async throws {
        let client = Client(supportsSummary: true, includesInlineThread: true)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        let marker = HostedReviewWording.inlineFeedbackLabel(isExpanded: false, oldLine: nil, newLine: 1)
        try focus(try #require(element(marker, in: window)))
        await settleFocus(in: window)
        await client.holdRead()
        defer { Task { await client.releaseRead() } }
        fixture.session.refresh()
        try #require(await waitUntil("the read removing writable controls while leaving the feedback marker focused") {
            fixture.session.isReading && element("Comment on new line 1", in: window) == nil
                && element(marker, in: window)?.isAccessibilityFocused?() == true
        })
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows == 2 }))
        try #require(window.makeFirstResponder(rail) && window.firstResponder === rail)
        await settleFocus(in: window)
        await client.releaseRead()
        await fixture.session.readTask?.value
        await settleFocus(in: window)
        #expect(window.firstResponder === rail)
        #expect(element(marker, in: window)?.isAccessibilityFocused?() != true)
    }

    @Test(.timeLimit(.minutes(1))) func removalOfWideDiffReplyFocusesTheDiffHeading() async throws {
        let client = Client(supportsSummary: true, includesInlineThread: true)
        let fixture = try await Fixture(size: NSSize(width: 1_200, height: 760), client: client)
        defer { fixture.close() }
        let window = fixture.window
        try openInlineThread(in: window)
        try focus(try #require(element("Reply", in: window)))
        await settleFocus(in: window)
        try #require(element("Reply", in: window)?.isAccessibilityFocused?() == true)
        await client.holdRead()
        defer { Task { await client.releaseRead() } }
        fixture.session.refresh()
        try #require(await waitUntil("the active wide Diff reflecting the held refresh") {
            fixture.session.isReading && element("Comment on new line 1", in: window) == nil
        })
        await client.removeInlineThread()
        await client.releaseRead()
        await fixture.session.readTask?.value
        try #require(element("Reply", in: window) == nil)
        let heading = NSAccessibility.Role(rawValue: "AXHeading")
        let marker = HostedReviewWording.inlineFeedbackLabel(isExpanded: true, oldLine: nil, newLine: 1)
        try #require(element(marker, in: window) != nil)
        try #require(await waitUntil("native focus arriving at the wide Diff heading") {
            elements("Diff", in: window, roles: [heading]).contains { $0.isAccessibilityFocused?() == true }
        })
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["revision", "omission", "header"])
    func replacingAWidePatchHandsLostFocusToTheHeadingUnlessTheHeaderOwnsIt(change: String) async throws {
        let client = Client(supportsSummary: true)
        let fixture = try await Fixture(size: NSSize(width: 1_200, height: 760), client: client)
        defer { fixture.close() }
        let window = fixture.window
        try focus(try #require(element("Comment on new line 1", in: window)))
        await settleFocus(in: window)
        await client.holdRead()
        defer { Task { await client.releaseRead() } }
        fixture.session.refresh()
        try #require(await waitUntil("the comment disappearing during the held read") {
            fixture.session.isReading && element("Comment on new line 1", in: window) == nil
        })
        if change == "revision" { await client.advanceRevision() }
        else { await client.setPatch(nil) }
        await client.releaseRead()
        await fixture.session.readTask?.value
        if change == "header" {
            // Render the replacement before giving the queued heading task a main-actor turn.
            try #require(!elements(HostedReviewWording.patchUnavailable, in: window, roles: [.staticText]).isEmpty)
            try focus(try #require(element("Open in Browser", in: window)))
        }
        await settleFocus(in: window)
        if change == "revision" {
            #expect(fixture.session.snapshot?.revision.head == "new-head")
        } else {
            #expect(!elements(HostedReviewWording.patchUnavailable, in: window, roles: [.staticText]).isEmpty)
        }
        let heading = NSAccessibility.Role(rawValue: "AXHeading")
        if change == "header" {
            #expect(element("Open in Browser", in: window)?.isAccessibilityFocused?() == true)
        } else {
            #expect(elements("Diff", in: window, roles: [heading]).contains { $0.isAccessibilityFocused?() == true })
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["missing", "restored", "ambiguous"])
    func anInvalidRowCannotRecoverFocusWhenDiffReopens(change: String) async throws {
        let client = Client(supportsSummary: true)
        let prefix = "@@ -1,80 +1,80 @@\n" + (1...80).map { " line \($0)" }.joined(separator: "\n")
        let long = prefix + "\n@@ -100 +100 @@\n-old\n+new"
        await client.setPatch(long)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        let scroll = try #require(diffScroll(in: window))
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: clip.documentRect.maxY))
        scroll.reflectScrolledClipView(clip)
        try #require(await waitUntil("the bottom row mounting") { element("Comment on new line 100", in: window) != nil })
        try focus(try #require(element("Comment on new line 100", in: window)))
        await settleFocus(in: window)
        try #require(clip.bounds.minY > 100)
        try #require(press("Review", in: window))
        if change == "ambiguous" { await client.setFilePaths(["Policy.swift", "Policy.swift"]) }
        else { await client.setPatch(prefix) }
        fixture.session.refresh()
        await fixture.session.readTask?.value
        await settleFocus(in: window)
        if change != "missing" {
            await client.setFilePaths(["Policy.swift", "Rules.swift"])
            await client.setPatch(long)
            fixture.session.refresh()
            await fixture.session.readTask?.value
            await settleFocus(in: window)
        }
        try #require(press("Diff", in: window))
        await settleFocus(in: window)
        #expect(abs(clip.bounds.minY - clip.documentRect.minY) < 10)
        #expect(element("Diff", in: window)?.isAccessibilityFocused?() == true)
        #expect(element("Comment on new line 100", in: window)?.isAccessibilityFocused?() != true)
    }

    @Test func compactPaneSwitchKeepsTheRailAndExcludesTheHiddenEditor() async throws {
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: Client(supportsSummary: true))
        defer { fixture.close() }
        let window = fixture.window

        await Task.yield()
        try #require(element("Diff", in: window) != nil)
        #expect(element("Open Link…", in: window) != nil)
        try #require(element("Review and Post…", in: window) == nil)
        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: window.contentView))
        #expect(!editor.acceptsFirstResponder)
        try #require(press("Review", in: window))
        try #require(await waitUntil("the visible Review composer") {
            element("Review and Post…", in: window) != nil && editor.acceptsFirstResponder
        })
        let leftArrow = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: leftArrow,
            charactersIgnoringModifiers: leftArrow, isARepeat: false, keyCode: 123))
        window.sendEvent(key)
        await Task.yield()
        #expect(element("Review and Post…", in: window) == nil)
        try #require(press("Review", in: window))
        try #require(await waitUntil("the editor being reachable after keyboard switching") { editor.acceptsFirstResponder })
        let point = editor.convert(NSPoint(x: 10, y: 10), to: nil)
        #expect(window.contentView?.hitTest(point)?.isDescendant(of: editor) == true)
        #expect(window.makeFirstResponder(editor))
        #expect(window.firstResponder === editor)

        try #require(press("Diff", in: window))
        try #require(await waitUntil("the Review composer leaving accessibility traversal") {
            element("Review and Post…", in: window) == nil
        })
        #expect(window.firstResponder !== editor)
        _ = window.makeFirstResponder(editor)
        #expect(window.firstResponder !== editor)
        #expect(editor.isHiddenOrHasHiddenAncestor)
        #expect(window.contentView?.hitTest(point)?.isDescendant(of: editor) != true)
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first))
        try #require(window.makeFirstResponder(rail) && window.firstResponder === rail)
        var reachedAnotherResponder = false
        for _ in 0..<12 {
            let previous = window.firstResponder
            window.selectNextKeyView(nil)
            if let current = window.firstResponder, current !== previous { reachedAnotherResponder = true }
            #expect(window.firstResponder !== editor)
        }
        #expect(reachedAnotherResponder)
        #expect(nativeView(HostedFeedbackTextView.self, in: window.contentView) === editor)
    }

    @Test func collapsingPrefersTheNativePaneHoldingFocus() async throws {
        let fixture = try await Fixture(size: NSSize(width: 1_200, height: 760), client: Client(supportsSummary: true))
        defer { fixture.close() }
        let window = fixture.window
        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: window.contentView))
        #expect((editor.enclosingScrollView?.frame.width ?? 0) >= 240)
        try #require(window.makeFirstResponder(editor))
        try #require(window.firstResponder === editor)
        #expect(!fixture.session.hasUnsettledSummary)
        #expect(element("Diff", in: window) == nil)

        window.setContentSize(NSSize(width: 800, height: 640))
        await Task.yield()
        try #require(element("Diff", in: window) != nil)
        #expect(element("Review and Post…", in: window) != nil)
        #expect(window.firstResponder === editor)
        #expect(nativeView(HostedFeedbackTextView.self, in: window.contentView) === editor)
    }

    @Test func collapsingKeepsTheFocusedSummaryWhenItIsClippedByTheReviewScrollView() async throws {
        let client = Client(supportsSummary: true, extraRequestDiscussions: 20)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window

        try #require(press("Review", in: window))
        try #require(press("Diff", in: window))
        window.setContentSize(NSSize(width: 1_200, height: 760))
        await Task.yield()
        try #require(element("Diff", in: window) == nil)

        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: window.contentView))
        let editorScroll = try #require(editor.enclosingScrollView)
        let reviewScroll = try #require(editorScroll.enclosingScrollView)
        try #require(window.makeFirstResponder(editor))
        let clip = reviewScroll.contentView
        let end = clip.isFlipped ? clip.documentRect.maxY - clip.bounds.height : clip.documentRect.minY
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: end))
        reviewScroll.reflectScrolledClipView(clip)
        window.contentView?.layoutSubtreeIfNeeded()
        try #require(window.firstResponder === editor)
        try #require(editorScroll.visibleRect.isEmpty)
        try #require(!fixture.session.hasUnsettledSummary)

        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let diffScroll = try #require(nativeView(NSScrollView.self, in: split.arrangedSubviews.last, matching: {
            $0 !== reviewScroll && !$0.isDescendant(of: reviewScroll)
        }))
        let paneFocus = HostedReviewPaneFocus()
        paneFocus.diff = diffScroll
        paneFocus.review = reviewScroll
        #expect(paneFocus.responderPane == .review)

        window.setContentSize(NSSize(width: 800, height: 640))
        await Task.yield()
        try #require(element("Diff", in: window) != nil)
        #expect(window.firstResponder === editor)
        #expect(!editorScroll.isHiddenOrHasHiddenAncestor)
        #expect(nativeView(HostedFeedbackTextView.self, in: window.contentView) === editor)
    }

    @Test func theBreakpointUsesCenterWidthAndKeepsTheLastChosenPaneWhenRailHasFocus() async throws {
        let fixture = try await Fixture(size: NSSize(width: 1_000, height: 640), client: Client(supportsSummary: true))
        defer { fixture.close() }
        let window = fixture.window
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        func allocate(_ width: CGFloat) async throws {
            // SwiftUI can reconcile the native divider after the first geometry notification.
            for _ in 0..<4 {
                split.setPosition(split.bounds.width - split.dividerThickness - width, ofDividerAt: 0)
                await Task.yield()
                window.contentView?.layoutSubtreeIfNeeded()
                if split.arrangedSubviews.last?.frame.width == width { return }
            }
            try #require(split.arrangedSubviews.last?.frame.width == width)
        }

        try await allocate(719)
        try #require(element("Diff", in: window) != nil)
        try #require(press("Review", in: window))
        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: window.contentView))
        try #require(await waitUntil("the explicit Review pane") { element("Review and Post…", in: window) != nil })

        try await allocate(720)
        #expect(element("Diff", in: window) == nil)
        #expect(element("Review and Post…", in: window) != nil)

        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first))
        try #require(window.makeFirstResponder(rail))
        try #require(window.firstResponder === rail)
        try await allocate(719)
        #expect(element("Diff", in: window) != nil)
        #expect(element("Review and Post…", in: window) != nil)
        #expect(window.firstResponder === rail)
        #expect(nativeView(HostedFeedbackTextView.self, in: window.contentView) === editor)
    }

    @Test func theInjectedGitLabFixtureProducesCurrentFeedbackAndCanAdvanceWithoutWrites() async throws {
        let provider = DebugHostedReviewFixture()
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let snapshot = try #require(fixture.session.snapshot)
        #expect(snapshot.request.title == "Harden route policy")
        #expect(snapshot.files.count == 150)
        #expect(fixture.session.drafts.count == 4)
        #expect(fixture.session.inlineFeedback.unavailableDrafts.isEmpty)
        let feedback = fixture.session.inlineFeedback.files.values.flatMap { $0.rows.values }
        #expect(feedback.reduce(0) { $0 + $1.threads.count } == 20)
        let policy = try #require(fixture.session.inlineFeedback.files[Data(DebugHostedReviewFixture.policy.utf8)])
        #expect(policy.rows.values.contains(where: { $0.threads.count == 2 }))
        #expect(snapshot.revision.head.hasPrefix("49cbe18"))

        await provider.advanceRevision()
        fixture.session.refresh()
        await fixture.session.readTask?.value
        #expect(fixture.session.snapshot?.revision.head.hasPrefix("b70c3a9") == true)
        #expect(fixture.session.inlineFeedback.unavailableDrafts.count == 3)
        #expect(fixture.session.drafts == (try await provider.pendingDrafts(in: DebugHostedReviewFixture.project, number: 2461)))
        #expect(await provider.mutations.isEmpty)
    }

    @Test func confirmedReplyStaysVisibleInBothPanesWhenRefreshFails() async throws {
        let client = Client(supportsSummary: true, includesInlineThread: true)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        window.appearance = NSAppearance(named: .darkAqua)
        await client.failSnapshotAfterThreadWrite()
        try await postInlineReply("Confirmed from Diff", in: window)
        try #require(await waitUntil("the failed refresh after the confirmed reply") {
            window.attachedSheet == nil && !fixture.session.isWriting
                && fixture.session.presentedIssue == .review(.transport)
        })
        let staticText: Set<NSAccessibility.Role> = [.staticText]
        #expect(element("Review and Post…", in: window) == nil)
        #expect(elements("Reply posted.", in: window, roles: staticText).count == 1)
        let refreshFailure = "Gitter could not reach the provider. Try refreshing the review."
        #expect(elements(refreshFailure, in: window, roles: staticText).count == 1)
        #expect(element("Review Recovery", in: window) == nil)
        #expect(!fixture.session.needsReconciliation)

        try #require(press("Review", in: window))
        #expect(elements("Reply posted.", in: window, roles: staticText).count == 1)
        #expect(elements(refreshFailure, in: window, roles: staticText).count == 1)
        fixture.session.refresh()
        await fixture.session.readTask?.value
        #expect(fixture.session.presentedIssue == nil)
        #expect(elements(refreshFailure, in: window, roles: staticText).isEmpty)
        #expect(elements("Reply posted.", in: window, roles: staticText).count == 1)
        fixture.session.selectRequest(2)
        await fixture.session.readTask?.value
        #expect(fixture.session.snapshot?.request.number == 2)
        #expect(elements("Reply posted.", in: window, roles: staticText).isEmpty)
        #expect(await client.writes == [.init(operation: .reply("Confirmed from Diff"), target: .gitHub(rootCommentID: 27))])
    }

    @Test func anUncertainReplyOffersOneRecoveryDestinationFromEitherPane() async throws {
        let client = Client(supportsSummary: true, extraRequestDiscussions: 18, includesInlineThread: true)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        await client.makeNextThreadWriteAmbiguous()
        try await postInlineReply("  Keep this exact copy.  ", in: window)
        try #require(await waitUntil("the ambiguous reply closing into recovery") {
            window.attachedSheet == nil && !fixture.session.isWriting && fixture.session.needsReconciliation
        })
        let staticText: Set<NSAccessibility.Role> = [.staticText]
        #expect(elements("Reply posted.", in: window, roles: staticText).isEmpty)
        #expect(elements("Write outcome unconfirmed.", in: window, roles: staticText).count == 1)
        #expect(element("Reply Copies for Recovery", in: window) == nil)
        #expect(elements("Review Recovery", in: window).count == 1)
        try #require(press("Review Recovery", in: window))
        await settleFocus(in: window)
        try #require(element("Reply Copies for Recovery", in: window) != nil)
        #expect(elements("Write outcome unconfirmed.", in: window, roles: staticText).count == 1)
        #expect(elements("Review Recovery", in: window).count == 1)
        #expect(element("I Checked the Outcome", in: window)?.isAccessibilityEnabled?() == false)
        try #require(press("Reply Copies for Recovery", in: window))
        try #require(element("Copy Reply", in: window) != nil)
        let copy = try #require(fixture.session.replyRecoveries.first)
        #expect(copy.body.utf8.elementsEqual("  Keep this exact copy.  ".utf8))
        #expect(copy.target.number == 1)

        fixture.session.refresh()
        await fixture.session.readTask?.value
        try #require(await waitUntil("a refresh enabling acknowledgement") {
            element("I Checked the Outcome", in: window)?.isAccessibilityEnabled?() == true
        })
        try #require(press("Review Recovery", in: window))
        let recoveryHeading = try #require(elements("Recovery", in: window,
            roles: [.staticText, NSAccessibility.Role(rawValue: "AXHeading")]).first)
        let reviewScroll = try #require(diffScroll(in: window))
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let rail = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first))
        try #require(window.makeFirstResponder(rail) && window.firstResponder === rail)
        reviewScroll.contentView.scroll(to: NSPoint(x: 0, y: 1_000))
        reviewScroll.reflectScrolledClipView(reviewScroll.contentView)
        try #require(reviewScroll.contentView.bounds.minY > 0)
        try #require(press("Review Recovery", in: window))
        await settleFocus(in: window)
        #expect(reviewScroll.contentView.bounds.minY < 40)
        #expect(recoveryHeading.accessibilityFrame?().height ?? 0 > 0)
        #expect(elements("Recovery", in: window, roles: [NSAccessibility.Role(rawValue: "AXHeading")]).contains {
            $0.isAccessibilityFocused?() == true
        })
        reviewScroll.contentView.scroll(to: NSPoint(x: 0, y: 1_000))
        reviewScroll.reflectScrolledClipView(reviewScroll.contentView)
        try #require(reviewScroll.contentView.bounds.minY > 0)
        try #require(press("Review Recovery", in: window))
        await settleFocus(in: window)
        #expect(reviewScroll.contentView.bounds.minY < 40)
        #expect(fixture.session.replyRecoveries == [copy])
        #expect(await client.writes == [.init(operation: .reply(copy.body), target: .gitHub(rootCommentID: 27))])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func acknowledgingASubmissionClearsItsActiveWarningAndPreservesKnownResults(
        feedbackPublished: Bool, verdictApplied: Bool
    ) async throws {
        let detail = verdictApplied ? "GitLab could not verify that all feedback was published."
            : "GitLab could not verify that the verdict was recorded."
        let result = HostedSubmission(feedbackPublished: feedbackPublished, verdictApplied: verdictApplied,
            message: detail, requiresReconciliation: true)
        let provider = DebugHostedReviewFixture(submissionResult: result)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let window = fixture.window
        let earlierReply = feedbackPublished && verdictApplied
        if earlierReply {
            let actions = try #require(fixture.session.snapshot?.threadActions["23"])
            fixture.session.beginThreadReply(to: actions)
            let reply = try #require(fixture.session.threadReply)
            try #require(await fixture.session.postThreadReply("Earlier reply.", presented: reply))
            try #require(elements("Reply posted.", in: window, roles: [.staticText]).count == 1)
        }
        fixture.session.verdict = .requestChanges
        try #require(press("Review", in: window))
        try #require(press("Review and Post…", in: window))
        try #require(await waitUntil("the comment confirmation attaching") { window.attachedSheet != nil })
        try #require(press("Post Review", in: try #require(window.attachedSheet)))
        try #require(await waitUntil("the uncertain submission finishing") {
            window.attachedSheet == nil && !fixture.session.isWriting && fixture.session.needsReconciliation
        })
        let warning = "Write outcome unconfirmed."
        let known = [(feedbackPublished, "Review feedback posted."), (verdictApplied, "Review verdict recorded.")]
        let staticText: Set<NSAccessibility.Role> = [.staticText]
        for pane in ["Diff", "Review"] {
            try #require(press(pane, in: window))
            #expect(elements(warning, in: window, roles: staticText).count == 1)
            #expect(elements("Reply posted.", in: window, roles: staticText).isEmpty)
            for (confirmed, text) in known {
                #expect(elements(text, in: window, roles: staticText).count == (confirmed ? 1 : 0))
            }
        }
        #expect(element("I Checked the Outcome", in: window)?.isAccessibilityEnabled?() == false)
        fixture.session.refresh()
        await fixture.session.readTask?.value
        #expect(elements(warning, in: window, roles: staticText).count == 1)
        try #require(press("I Checked the Outcome", in: window))
        try #require(!fixture.session.needsReconciliation)
        #expect(elements(warning, in: window, roles: staticText).isEmpty)
        for (confirmed, text) in known {
            #expect(elements(text, in: window, roles: staticText).count == (confirmed ? 1 : 0))
        }
        #expect(elements(detail, in: window, roles: staticText).count == 1)

        try #require(press("Reply", in: window))
        try await postOpenReply("A separate confirmed reply.", in: window)
        try #require(await waitUntil("the confirmed reply settling") {
            window.attachedSheet == nil && !fixture.session.isWriting && fixture.session.threadOutcome == .replyPosted
        })
        try #require(press("Diff", in: window))
        #expect(elements("Reply posted.", in: window, roles: staticText).count == 1)
        #expect(elements(warning, in: window, roles: staticText).isEmpty)
        for (confirmed, text) in known {
            #expect(elements(text, in: window, roles: staticText).count == (confirmed ? 1 : 0))
        }
        #expect(elements(detail, in: window, roles: staticText).isEmpty)
        #expect(await provider.mutations.count == (earlierReply ? 3 : 2))
    }

    @Test func aDefinitivelyDeclinedVerdictKeepsConfirmedPublicationVisible() async throws {
        let detail = "GitLab did not record the requested changes verdict."
        let provider = DebugHostedReviewFixture(submissionResult: HostedSubmission(
            feedbackPublished: true, verdictApplied: false, message: detail))
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let session = fixture.session
        session.verdict = .requestChanges
        session.prepareSubmission()
        try #require(session.confirmation?.verdict == .requestChanges)
        await session.confirmSubmission()?.value
        for pane in ["Review", "Diff"] {
            try #require(press(pane, in: fixture.window))
            #expect(elements("Review feedback posted.", in: fixture.window, roles: [.staticText]).count == 1)
            #expect(elements("Review needs attention.", in: fixture.window, roles: [.staticText]).count == 1)
            #expect(elements("Review verdict recorded.", in: fixture.window, roles: [.staticText]).isEmpty)
            if pane == "Review" {
                #expect(elements(detail, in: fixture.window, roles: [.staticText]).count == 1)
            }
        }
        #expect(!session.needsReconciliation)
        #expect(await provider.mutations.count == 1)
    }

    @Test(arguments: [false, true])
    func confirmedDraftChangesRemainVisibleWhenThePendingDraftReadFails(deleting: Bool) async throws {
        let other = HostedDraft(id: "other", body: "Separate request", anchor: nil, revision: nil)
        let provider = DebugHostedReviewFixture(otherRequestDraft: other, failFirstPendingReadAfterWrite: true)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let session = fixture.session
        let draft = try #require(session.drafts.first)
        let moved = HostedLineAnchor(oldPath: DebugHostedReviewFixture.policy, newPath: DebugHostedReviewFixture.policy,
                                     oldLine: 60, newLine: 60)
        if deleting { try #require(await session.deleteDraft(draft)) }
        else { try #require(await session.saveDraft(body: draft.body, anchor: moved, editing: draft)) }
        #expect(session.drafts.contains(draft))
        #expect(!session.canEdit)
        let outcome = deleting ? "Draft deleted." : "Draft saved."
        for pane in ["Review", "Diff"] {
            try #require(press(pane, in: fixture.window))
            #expect(elements(outcome, in: fixture.window, roles: [.staticText]).count == 1)
            #expect(elements("Gitter could not reach the provider. Try refreshing the review.",
                             in: fixture.window, roles: [.staticText]).count == 1)
        }
        let changed = HostedDraft(id: draft.id, body: draft.body, anchor: moved, revision: session.snapshot?.revision)
        #expect(await provider.mutations == [deleting ? .delete(draft) : .save(changed)])
        session.refresh()
        await session.readTask?.value
        #expect(session.canEdit && !session.drafts.contains(draft))
        session.selectRequest(2462)
        await session.readTask?.value
        #expect(session.drafts == [other])
        #expect(elements(outcome, in: fixture.window, roles: [.staticText]).isEmpty)
    }

    @Test func recoveryNavigationKeepsAMarkedSummaryInFocusUntilItSettles() async throws {
        let fixture = try await Fixture(recoveryBodies: ["Retained reply"], recoveriesAcknowledged: true,
            size: NSSize(width: 800, height: 640), client: Client(supportsSummary: true, extraRequestDiscussions: 18))
        defer { fixture.close() }
        let window = fixture.window
        fixture.session.refresh()
        await fixture.session.readTask?.value
        try #require(fixture.session.snapshot != nil && !fixture.session.needsReconciliation)
        try #require(press("Review", in: window))
        await settleFocus(in: window)
        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: window.contentView))
        try #require(editor.acceptsFirstResponder && window.makeFirstResponder(editor) && window.firstResponder === editor)
        editor.setMarkedText("保", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText() && fixture.session.hasUnsettledSummary)
        let marked = editor.markedRange()
        let scroll = try #require(diffScroll(in: window))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 120))
        scroll.reflectScrolledClipView(scroll.contentView)
        let offset = scroll.contentView.bounds.minY
        try #require(offset > 40)
        #expect(element("Review Recovery", in: window)?.isAccessibilityEnabled?() == false)
        _ = press("Review Recovery", in: window)
        await settleFocus(in: window)
        #expect(scroll.contentView.bounds.minY == offset)
        #expect(window.firstResponder === editor)
        #expect(editor.markedRange() == marked)
        #expect(fixture.session.summary.isEmpty)

        editor.insertText("保持", replacementRange: marked)
        try #require(!fixture.session.hasUnsettledSummary)
        #expect(element("Review Recovery", in: window)?.isAccessibilityEnabled?() == true)
        try #require(press("Review Recovery", in: window))
        await settleFocus(in: window)
        #expect(scroll.contentView.bounds.minY < 40)
        #expect(window.firstResponder !== editor)
        #expect(fixture.session.summary == "保持")
        #expect(fixture.session.replyRecoveries.map(\.body) == ["Retained reply"])
        #expect(await fixture.client.writes.isEmpty)
    }

    @Test func confirmationCancelAndRevisionRefusalKeepAllFourExactDraftsInTheirScope() async throws {
        let other = HostedDraft(id: "other", body: "Second request only.", anchor: nil, revision: nil)
        let provider = DebugHostedReviewFixture(otherRequestDraft: other)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let window = fixture.window
        let session = fixture.session
        let before = session.drafts
        let beforeBodies = before.map { Data($0.body.utf8) }
        let revision = try #require(session.snapshot?.revision)
        let summary = "Verify **the route policy** before rollout."
        session.summary = summary
        try #require(press("Review", in: window))
        try #require(press("Review and Post…", in: window))
        try #require(await waitUntil("the exact review confirmation attaching") { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        let confirmation = try #require(session.confirmation)
        #expect(confirmation.project.path == "platform/router")
        #expect(confirmation.connection.identity.username == "Maya Chen")
        #expect(confirmation.number == 2461)
        #expect(confirmation.revision == revision)
        #expect(confirmation.verdict == .comment)
        #expect(confirmation.summary.utf8.elementsEqual(summary.utf8))
        #expect(confirmation.drafts == before && before.map(\.id) == ["1", "2", "3", "4"])
        #expect(confirmation.drafts.map { Data($0.body.utf8) } == beforeBodies)
        let staticText: Set<NSAccessibility.Role> = [.staticText]
        for label in ["platform/router · https://gitlab.review.invalid", "Maya Chen · GitLab · https://gitlab.review.invalid",
                      "!2461", "Comment", revision.base, revision.head, try #require(revision.start),
                      "Verify the route policy before rollout."] + before.map(\.body) {
            #expect(!elements(label, in: sheet, roles: staticText).isEmpty, "Confirmation omitted \(label)")
        }
        #expect(!elements("GitLab will publish every draft pending for this account on this merge request",
                          in: sheet, prefix: true, roles: staticText).isEmpty)
        #expect(elements(other.body, in: sheet, roles: staticText).isEmpty)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(sheet.performKeyEquivalent(with: escape))
        try #require(await waitUntil("Escape closing the confirmation") { window.attachedSheet == nil })
        #expect(session.drafts == before)
        #expect(session.drafts.map { Data($0.body.utf8) } == beforeBodies)
        #expect(session.summary.utf8.elementsEqual(summary.utf8))
        #expect(await provider.mutations.isEmpty)

        try #require(press("Review and Post…", in: window))
        try #require(await waitUntil("the same review confirmation reopening") { window.attachedSheet != nil })
        await provider.advanceRevision()
        try #require(press("Post Review", in: try #require(window.attachedSheet)))
        try #require(await waitUntil("the stale confirmation refusing the post") {
            window.attachedSheet == nil && !session.isWriting && session.presentedIssue == .review(.revisionChanged)
        })
        #expect(session.drafts == before)
        #expect(session.drafts.map { Data($0.body.utf8) } == beforeBodies)
        #expect(session.summary.utf8.elementsEqual(summary.utf8))
        #expect(element("Review and Post…", in: window) != nil)
        #expect(await provider.mutations.isEmpty)
        session.refresh()
        await session.readTask?.value
        #expect(session.drafts == before)
        #expect(session.drafts.map { Data($0.body.utf8) } == beforeBodies)
        #expect(await provider.mutations.isEmpty)
        session.selectRequest(2462)
        await session.readTask?.value
        #expect(session.drafts == [other])
    }

    @Test func postedGitLabReviewRemainsVisibleAfterSwitchingToDiff() async throws {
        let provider = DebugHostedReviewFixture()
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: provider)
        defer { fixture.close() }
        let window = fixture.window
        let revision = try #require(fixture.session.snapshot?.revision)
        let drafts = fixture.session.drafts
        try #require(press("Review", in: window))
        try #require(press("Review and Post…", in: window))
        try #require(await waitUntil("the comment confirmation attaching") { window.attachedSheet != nil })
        try #require(press("Post Review", in: try #require(window.attachedSheet)))
        try #require(await waitUntil("the confirmed review finishing") {
            window.attachedSheet == nil && !fixture.session.isWriting && fixture.session.submission?.feedbackPublished == true
        })
        let staticText: Set<NSAccessibility.Role> = [.staticText]
        #expect(elements("Review feedback posted.", in: window, roles: staticText).count == 1)
        try #require(press("Diff", in: window))
        #expect(elements("Review feedback posted.", in: window, roles: staticText).count == 1)
        #expect(element("Review Recovery", in: window) == nil)
        #expect(fixture.session.drafts.isEmpty)
        #expect(await provider.mutations == [.submit(revision: revision, drafts: drafts, summary: "", verdict: .comment)])
    }

    @Test func reviewPutsPostingBeforeTheRequestDraftCards() async throws {
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), injected: DebugHostedReviewFixture())
        defer { fixture.close() }
        let window = fixture.window
        try #require(press("Review", in: window))
        let post = try #require(element("Review and Post…", in: window))
        let draft = try #require(elements("Please update the rollout notes.", in: window, roles: [.staticText]).first)
        let postFrame = try #require(post.accessibilityFrame?())
        let draftFrame = try #require(draft.accessibilityFrame?())
        #expect(postFrame.midY > draftFrame.midY)
    }

    @Test func publishedRequestDiscussionFormatsMarkdownAlongsideProviderText() async throws {
        let body = """
        I reviewed the changes with @reviewer.

        ### Follow up

        - **Correctness**: Check `Sources/Example.swift`.
        - Revisit `abc1234`.

        *Automated review for @reviewer.*

        <!-- provider metadata -->
        """
        let fixture = try await Fixture(size: NSSize(width: 800, height: 900),
            client: Client(supportsSummary: true, requestDiscussionBody: body))
        defer { fixture.close() }
        let window = fixture.window
        try #require(press("Review", in: window))
        let staticText: Set<NSAccessibility.Role> = [.staticText]
        // The author confirms the discussion card is mounted before looking for formatted content.
        try #require(!elements("Read-only reviewer", in: window, roles: staticText).isEmpty)
        let textRoles = staticText.union([.init(rawValue: "AXHeading")])
        for text in ["Follow up", "Correctness: Check Sources/Example.swift.", "Revisit abc1234.",
                     "Automated review for @reviewer.", "<!-- provider metadata -->"] {
            let matches = elements(text, in: window, roles: textRoles)
            #expect(matches.contains { ($0.accessibilityFrame?().height ?? 0) > 0 }, Comment(rawValue: text))
        }
        #expect(elements("•", in: window, roles: staticText).count == 2)
        #expect(elements(body, in: window, roles: staticText).isEmpty)
        #expect(fixture.session.inlineFeedback.requestThreads.first?.root.body == body)
    }

    @Test func aRefusedInlineReplyLeavesTheExactEditAndDoesNotSwitchPanes() async throws {
        let client = Client(supportsSummary: true, includesInlineThread: true)
        let fixture = try await Fixture(size: NSSize(width: 800, height: 640), client: client)
        defer { fixture.close() }
        let window = fixture.window
        await client.holdRefusedWrite()
        defer { await client.releaseWrite() }
        try await postInlineReply(" Keep after refusal. ", in: window)
        let sheet = try #require(window.attachedSheet)
        await client.releaseWrite()
        try #require(await waitUntil("the definite reply refusal") {
            !fixture.session.isWriting && fixture.session.presentedIssue == .review(.permissionDenied)
        })
        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: sheet.contentView))
        #expect(window.attachedSheet === sheet)
        #expect(editor.string.utf8.elementsEqual(" Keep after refusal. ".utf8))
        #expect(fixture.session.replyRecoveries.isEmpty)
        #expect(await client.writes == [.init(operation: .reply(" Keep after refusal. "), target: .gitHub(rootCommentID: 27))])
        try #require(press("Cancel", in: sheet))
        try #require(await waitUntil("the explicit discard confirmation") { sheet.attachedSheet != nil })
        try #require(nativeButton("Discard Reply", in: sheet.attachedSheet?.contentView)).performClick(nil)
        try #require(await waitUntil("the inline reply composer closing") { window.attachedSheet == nil })
        #expect(element("Review and Post…", in: window) == nil)
        #expect(element("Reply", in: window) != nil)
        #expect(element("Review Recovery", in: window) == nil)
    }

    @Test func resizingKeepsTheSummaryEditorAndItsMarkedText() async throws {
        let fixture = try await Fixture(size: NSSize(width: 1_200, height: 760), client: Client(supportsSummary: true))
        defer { fixture.close() }
        let window = fixture.window
        try #require(await waitUntil("both panes at wide size") { element("Review and Post…", in: window) != nil })
        #expect(element("Diff", in: window) == nil)
        let editor = try #require(nativeView(HostedFeedbackTextView.self, in: window.contentView))
        try #require(window.makeFirstResponder(editor))
        editor.setMarkedText("保", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText() && fixture.session.hasUnsettledSummary)
        let marked = editor.markedRange()

        window.setContentSize(NSSize(width: 800, height: 640))
        await Task.yield()
        try #require(element("Diff", in: window) != nil)
        try #require(press("Diff", in: window))
        await Task.yield()
        try #require(!elements("Finish or discard the unsaved Review Summary before switching to Diff.",
            in: window, roles: [.staticText]).isEmpty)
        #expect(window.firstResponder === editor)
        #expect(editor.markedRange() == marked)
        let split = try #require(nativeView(NSSplitView.self, in: window.contentView))
        let files = try #require(nativeView(NSTableView.self, in: split.arrangedSubviews.first,
            matching: { $0.numberOfRows == 2 }))
        try #require(files.selectedRow == 0)
        _ = window.makeFirstResponder(files)
        try #require(window.firstResponder === editor)
        files.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        await Task.yield()
        #expect(files.selectedRow == 1)
        #expect(window.firstResponder === editor)
        #expect(editor.markedRange() == marked)
        #expect(fixture.session.selectedFile?.displayPath == "Policy.swift")
        #expect(fixture.session.summary.isEmpty)
        #expect(nativeView(HostedFeedbackTextView.self, in: window.contentView) === editor)

        editor.insertText("保持", replacementRange: marked)
        try #require(!fixture.session.hasUnsettledSummary)
        try clickRow(1, in: files, window: window)
        await Task.yield()
        #expect(element("Review and Post…", in: window) == nil && !editor.acceptsFirstResponder)
        #expect(fixture.session.selectedFile?.displayPath == "Rules.swift")
        #expect(fixture.session.summary == "保持")
        #expect(await fixture.client.writes.isEmpty)
    }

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
                if role == .staticText || role.rawValue == "AXHeading" {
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

    private func accessibilityDescendants(of node: AnyObject) -> [AnyObject] {
        [node] + (node.accessibilityChildren?() ?? []).flatMap { accessibilityDescendants(of: $0 as AnyObject) }
    }

    private func diffScroll(in window: NSWindow) -> NSScrollView? {
        let split = nativeView(NSSplitView.self, in: window.contentView)
        return nativeView(NSScrollView.self, in: split?.arrangedSubviews.last, matching: {
            $0.contentView.documentRect.height > $0.contentView.bounds.height
                && !$0.isHiddenOrHasHiddenAncestor && $0.enclosingScrollView == nil
        })
    }

    private func click(_ element: AnyObject, in window: NSWindow) throws {
        let frame = try #require(element.accessibilityFrame?())
        try clickPoint(window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY)), in: window)
    }

    private func focus(_ element: AnyObject) throws {
        let setFocus: ((Bool) -> Void)? = element.setAccessibilityFocused
        let setFocused = try #require(setFocus)
        setFocused(true)
        try #require(element.isAccessibilityFocused?() == true)
    }

    private func openInlineThread(in window: NSWindow) throws {
        let marker = HostedReviewWording.inlineFeedbackLabel(isExpanded: false, oldLine: nil, newLine: 1)
        try #require(press(marker, in: window))
    }

    private func postInlineReply(_ body: String, in window: NSWindow) async throws {
        try openInlineThread(in: window)
        try #require(press("Reply", in: window))
        try await postOpenReply(body, in: window)
    }

    private func postOpenReply(_ body: String, in window: NSWindow) async throws {
        try #require(await waitUntil("the inline reply editor gaining focus") {
            window.attachedSheet?.firstResponder is HostedFeedbackTextView
        })
        let sheet = try #require(window.attachedSheet)
        let editor = try #require(sheet.firstResponder as? HostedFeedbackTextView)
        editor.insertText(body, replacementRange: editor.selectedRange())
        try #require(await waitUntil("Post Reply enabling") { element("Post Reply", in: sheet)?.isAccessibilityEnabled?() == true })
        try #require(press("Post Reply", in: sheet))
    }

    private func settleFocus(in window: NSWindow) async {
        // SwiftUI first registers the targets from the new layout, then applies the focus request.
        for _ in 0..<4 {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func clickRow(_ row: Int, in table: NSTableView, window: NSWindow) throws {
        let frame = table.rect(ofRow: row)
        try clickPoint(table.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil), in: window)
    }

    private func clickPoint(_ point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    private func nativeView<View: NSView>(_ type: View.Type, in view: NSView?,
                                          matching predicate: (View) -> Bool = { _ in true }) -> View? {
        if let match = view as? View, predicate(match) { return match }
        for child in view?.subviews ?? [] {
            if let match = nativeView(type, in: child, matching: predicate) { return match }
        }
        return nil
    }

    @MainActor private final class Fixture {
        let client: Client
        let session: HostedReviewSession
        let window: NSWindow
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store: RepositoryStore
        private let cleanup: () -> Void

        init(recoveryBodies: [String] = [], recoveriesAcknowledged: Bool = false, resolutionDesired: Bool? = nil,
             size: NSSize = NSSize(width: 1_200, height: 800), client: Client = Client(),
             injected: DebugHostedReviewFixture? = nil) async throws {
            self.client = client
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            let (store, _, cleanup) = makeTestStore()
            self.store = store
            self.cleanup = cleanup
            let base = HostedRemote.gitHubBase
            let account = HostedConnection(provider: .gitHub, baseURL: base, identity: Client.account)
            let services = injected?.services(in: directory)
                ?? HostedReviewServices(connections: { [account] }, makeClient: { [client] _ in client },
                                        drafts: HostedDraftStore(directory: directory))
            let remote = injected == nil ? "https://github.com/org/repo.git" : DebugHostedReviewFixture.remote
            session = HostedReviewSession(remotes: [Remote(name: "origin", fetchURL: remote, pushURL: nil)], services: services)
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
            session.selectRequest(injected == nil ? 1 : DebugHostedReviewFixture.requestNumber)
            await session.readTask?.value
            store.hostedReview = session
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            window.animationBehavior = .none
            window.alphaValue = 0
            window.contentView = NSHostingView(rootView: HostedReviewView(session: session, bannerHeight: 0)
                .environment(store).environment(\.openURL, OpenURLAction { _ in .handled }))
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
        private var revision = HostedRevision(base: "base", head: "head", start: nil)
        private var patch: String? = "@@ -1 +1 @@\n-old\n+new"
        private var resolved = false
        private var nextSnapshotFails = false
        private var nextThreadWriteAmbiguous = false
        private var snapshotFailsAfterThreadWrite = false
        private var refusesWrite = false
        private var holdsWrite = false
        private var heldWrite: CheckedContinuation<Void, Never>?
        private var holdsRead = false
        private var heldRead: CheckedContinuation<Void, Never>?
        private var inlineResolved = false
        private var removedInlineThread = false
        private(set) var writes: [Write] = []

        private let supportsSummary: Bool
        private let extraRequestDiscussions: Int
        private var filePaths: [String]
        private let includesInlineThread: Bool
        private let requestDiscussionBody: String

        init(supportsSummary: Bool = false, extraRequestDiscussions: Int = 0,
             filePaths: [String] = ["Policy.swift", "Rules.swift"], includesInlineThread: Bool = false,
             requestDiscussionBody: String = "Read-only request discussion") {
            self.supportsSummary = supportsSummary
            self.extraRequestDiscussions = extraRequestDiscussions
            self.filePaths = filePaths
            self.includesInlineThread = includesInlineThread
            self.requestDiscussionBody = requestDiscussionBody
        }

        func identity() async throws -> HostedIdentity { Self.account }
        func openRequests(in project: HostedProject) async throws -> [HostedRequest] {
            [request(in: project, number: 1)]
        }
        func failNextSnapshot() { nextSnapshotFails = true }
        func failSnapshotAfterThreadWrite() { snapshotFailsAfterThreadWrite = true }
        func makeNextThreadWriteAmbiguous() { nextThreadWriteAmbiguous = true }
        func holdRead() { holdsRead = true }
        func releaseRead() {
            holdsRead = false
            heldRead?.resume()
            heldRead = nil
        }
        func setInlineResolved(_ value: Bool) { inlineResolved = value }
        func setFilePaths(_ paths: [String]) { filePaths = paths }
        func setPatch(_ patch: String?) { self.patch = patch }
        func advanceRevision() { revision = HostedRevision(base: "base", head: "new-head", start: nil) }
        func removeInlineThread() { removedInlineThread = true }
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
            if holdsRead { await withCheckedContinuation { heldRead = $0 } }
            if nextSnapshotFails {
                nextSnapshotFails = false
                throw HostedReviewError.transport
            }
            var notes = [
                HostedDiscussion(id: "17", author: "Fixture", body: "Outside-diff discussion",
                                 anchor: .init(oldPath: "Missing.swift", newPath: "Missing.swift", oldLine: nil, newLine: 100),
                                 revision: revision, isOutdated: false),
                HostedDiscussion(id: "25", author: "Read-only reviewer", body: requestDiscussionBody,
                                 anchor: nil, revision: nil, isOutdated: false)
            ] + (0..<extraRequestDiscussions).map { index in
                HostedDiscussion(id: "additional-\(index)", author: "Fixture", body: "Request discussion \(index)",
                                 anchor: nil, revision: nil, isOutdated: false)
            }
            let actions = HostedThreadActions(target: .init(project: project, number: number, id: .gitHub(rootCommentID: 17)),
                resolution: .init(gitHubThreadID: "fixture-thread", isResolved: resolved, canResolve: !resolved, canReopen: resolved))
            var threadActions = ["17": actions]
            if includesInlineThread, let path = filePaths.first {
                let anchor = HostedLineAnchor(oldPath: path, newPath: path, oldLine: nil, newLine: 1)
                if removedInlineThread {
                    notes.append(HostedDiscussion(id: "28", author: "Fixture", body: "Remaining read-only discussion",
                        anchor: anchor, revision: revision, isOutdated: false))
                } else {
                    notes.append(HostedDiscussion(id: "27", author: "Fixture", body: "Inline discussion",
                        anchor: anchor, revision: revision, isOutdated: false))
                    threadActions["27"] = HostedThreadActions(
                        target: .init(project: project, number: number, id: .gitHub(rootCommentID: 27)),
                        resolution: .init(gitHubThreadID: "inline-thread", isResolved: inlineResolved,
                            canResolve: !inlineResolved, canReopen: inlineResolved))
                }
            }
            let files = supportsSummary ? filePaths.map {
                HostedFile(oldPath: $0, newPath: $0, kind: .modified, patch: patch)
            } : []
            return HostedReviewSnapshot(request: request(in: project, number: number), revision: revision, files: files, discussions: notes,
                verdicts: [.comment], filesIncomplete: false, supportsSummary: supportsSummary, threadActions: threadActions)
        }

        func mutateThread(_ operation: HostedThreadOperation, on actions: HostedThreadActions, accountID: String) async throws {
            writes.append(.init(operation: operation, target: actions.target.id))
            if holdsWrite { await withCheckedContinuation { heldWrite = $0 } }
            if refusesWrite { throw HostedReviewError.permissionDenied }
            if nextThreadWriteAmbiguous {
                nextThreadWriteAmbiguous = false
                throw HostedReviewError.ambiguous
            }
            if snapshotFailsAfterThreadWrite {
                snapshotFailsAfterThreadWrite = false
                nextSnapshotFails = true
            }
            if case .setResolved(let value) = operation { resolved = value }
        }

        func submit(in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft], summary: String,
                    verdict: HostedVerdict) async throws -> HostedSubmission {
            throw HostedReviewError.unsupported
        }

        private func request(in project: HostedProject, number: Int) -> HostedRequest {
            HostedRequest(number: number, title: number == 1 ? "Fixture review" : "Separate review", author: "Fixture", sourceBranch: "feature",
                          targetBranch: "main", isDraft: false, isOpen: true, webURL: project.baseURL)
        }
    }
}
