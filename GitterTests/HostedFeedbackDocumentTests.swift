import AppKit
import Testing
@testable import Gitter

@MainActor
struct HostedFeedbackDocumentTests {
    @Test func switchingModesPreservesOriginalMarkdownBytes() {
        let source = "An _italic_ word and e\u{301}.\n\n"
        let document = HostedFeedbackDocument(source: source)

        #expect(document.mode == .richText)
        document.selectMode(.markdown)
        #expect(document.text.string.utf8.elementsEqual(source.utf8))
        document.selectMode(.richText)
        document.selectMode(.markdown)
        #expect(document.text.string.utf8.elementsEqual(source.utf8))
    }

    @Test func unsupportedDraftOpensAsEditableSource() {
        let source = "![diagram](https://example.invalid/image.png)"
        let document = HostedFeedbackDocument(source: source)

        #expect(document.mode == .markdown)
        #expect(!document.canUseRichText)
        #expect(document.text.string == source)
    }

    @Test func refusedSummaryRemainsVisibleAndBlocksPostingUntilSaved() {
        var stored = "Original"
        let document = HostedFeedbackDocument(source: stored)
        let edited = NSAttributedString(string: "Changed")

        document.edit(edited, read: { stored }, write: { _ in })

        #expect(document.problem == .writeRefused)
        #expect(document.text.string == "Changed")
        #expect(stored == "Original")

        document.publish(read: { stored }, write: { stored = $0 })

        #expect(document.problem == nil)
        #expect(stored == "Changed")
    }

    @Test func staleSummaryCannotOverwriteAnotherWindowsEdit() {
        var stored = "Original"
        let document = HostedFeedbackDocument(source: stored)
        document.edit(NSAttributedString(string: "Mine"), read: { stored }, write: { _ in })
        stored = "Newer"

        document.publish(read: { stored }, write: { stored = $0 })

        #expect(document.problem == .sourceChanged)
        #expect(document.text.string == "Mine")
        #expect(stored == "Newer")
        document.reload(stored)
        #expect(document.problem == nil)
        #expect(document.text.string == "Newer")
    }

    @Test func codeBlockRoundTripPreservesIndentedUnicodeAndTrailingNewline() {
        let source = "Before\n\n```swift\n\tlet 🧪 = `test`\n\n```\n\nAfter"
        let document = HostedFeedbackDocument(source: source)
        #expect(document.mode == .richText)
        #expect(document.text.string.contains("\tlet 🧪 = `test`\n"))

        var stored = source
        let edit = NSMutableAttributedString(attributedString: document.text)
        edit.append(NSAttributedString(string: " again"))
        document.edit(edit, read: { stored }, write: { stored = $0 })

        #expect(document.problem == nil)
        #expect(stored == "Before\n\n```swift\n\tlet 🧪 = `test`\n\n```\n\nAfter again")
    }

    @Test func plainUnsupportedEditCanContinueInMarkdownWithoutLosingText() {
        var stored = "Original"
        let document = HostedFeedbackDocument(source: stored)
        let pasted = "Original\n\n- @reviewer"

        document.edit(NSAttributedString(string: pasted), read: { stored }, write: { stored = $0 })

        #expect(document.problem == .format)
        #expect(stored == "Original")
        #expect(document.canUseMarkdown)
        #expect(document.selectMode(.markdown))
        document.publish(read: { stored }, write: { stored = $0 })
        #expect(document.problem == nil)
        #expect(stored == pasted)
    }

    @Test func nativeBoldCommandUsesUnicodeSelectionAndUndo() throws {
        var stored = "_Review_ 🧪 today"
        let document = HostedFeedbackDocument(source: stored)
        let editor = HostedFeedbackTextView(usingTextLayoutManager: true)
        editor.configure(focusesOnOpen: false)
        editor.show(document.text, mode: document.mode)
        editor.edited = { document.edit($0, read: { stored }, write: { stored = $0 }) }
        let undo = try #require(editor.undoManager)
        undo.groupsByEvent = false
        let selection = (document.text.string as NSString).range(of: "🧪")
        editor.setSelectedRange(selection)

        undo.beginUndoGrouping()
        editor.format(.bold)
        undo.endUndoGrouping()
        #expect(stored == "*Review* **🧪** today")
        #expect(editor.selectedRange() == selection)
        #expect(undo.canUndo)

        undo.undo()
        #expect(stored == "_Review_ 🧪 today")
        undo.redo()
        #expect(stored == "*Review* **🧪** today")
    }

    @Test func typingAtNewCodeBlockKeepsItsLanguageAndWhitespace() throws {
        var stored = ""
        let document = HostedFeedbackDocument(source: stored)
        let editor = HostedFeedbackTextView(usingTextLayoutManager: true)
        editor.configure(focusesOnOpen: false)
        editor.show(document.text, mode: document.mode)
        editor.edited = { document.edit($0, read: { stored }, write: { stored = $0 }) }
        let undo = try #require(editor.undoManager)
        undo.groupsByEvent = false

        undo.beginUndoGrouping()
        editor.format(.codeBlock)
        editor.setLanguage("swift")
        editor.insertText("\tlet 🧪 = 1\n\n", replacementRange: editor.selectedRange())
        undo.endUndoGrouping()

        #expect(document.problem == nil)
        #expect(stored == "```swift\n\tlet 🧪 = 1\n\n\n```")
    }

    @Test func undoingTypedTextRestoresOriginalMarkdownBytes() throws {
        let source = "An _italic_ source.\n\n"
        var stored = source
        let document = HostedFeedbackDocument(source: stored)
        let editor = HostedFeedbackTextView(usingTextLayoutManager: true)
        editor.configure(focusesOnOpen: false)
        editor.show(document.text, mode: document.mode)
        editor.edited = { document.edit($0, read: { stored }, write: { stored = $0 }) }
        let undo = try #require(editor.undoManager)
        undo.groupsByEvent = false
        // TextKit can materialize layout attributes while typing and restoring runs.
        editor.textStorage?.addAttribute(.paragraphStyle, value: NSParagraphStyle.default,
            range: NSRange(location: 0, length: 1))
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))

        undo.beginUndoGrouping()
        editor.insertText(" More", replacementRange: editor.selectedRange())
        undo.endUndoGrouping()
        #expect(stored == "An *italic* source. More")
        undo.undo()
        #expect(editor.string == "An italic source.")
        #expect(stored.utf8.elementsEqual(source.utf8))
    }

    @Test func markedTextBlocksSubmissionUntilCommitAndKeepsConflictingEdit() {
        var stored = "Original"
        var composing = false
        let document = HostedFeedbackDocument(source: stored)
        let editor = HostedFeedbackTextView(usingTextLayoutManager: true)
        editor.configure(focusesOnOpen: false)
        editor.show(document.text, mode: document.mode)
        editor.edited = { document.edit($0, read: { stored }, write: { stored = $0 }) }
        editor.composing = { composing = $0 }
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))

        editor.setMarkedText("仮", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
        editor.show(document.text, mode: document.mode)
        #expect(composing)
        #expect(editor.string == "仮")
        #expect(stored == "Original")

        stored = "Newer"
        editor.insertText("完成", replacementRange: editor.markedRange())
        #expect(!composing)
        #expect(editor.string == "完成")
        #expect(document.problem == .sourceChanged)
        #expect(stored == "Newer")
    }
}
