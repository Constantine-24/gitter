import AppKit
import SwiftUI

struct HostedFeedbackEditor: View {
    @Binding var source: String
    @Binding var blocksSubmission: Bool
    let title: String
    let prompt: String
    let height: CGFloat
    let canEdit: Bool
    let focusesOnOpen: Bool
    let isPaneVisible: Bool?
    @Environment(\.isEnabled) private var isEnabled
    @State private var document: HostedFeedbackDocument
    @State private var commands = HostedFeedbackCommands()
    @State private var language: String?
    @State private var isComposing = false
    @State private var confirmsDiscard = false
    @State private var showsLink = false
    @State private var linkLabel = ""
    @State private var linkDestination = ""
    @State private var linkNeedsLabel = false

    init(source: Binding<String>, blocksSubmission: Binding<Bool>, title: String, prompt: String, height: CGFloat,
         canEdit: Bool = true, focusesOnOpen: Bool = false, isPaneVisible: Bool? = nil) {
        _source = source
        _blocksSubmission = blocksSubmission
        self.title = title
        self.prompt = prompt
        self.height = height
        self.canEdit = canEdit
        self.focusesOnOpen = focusesOnOpen
        self.isPaneVisible = isPaneVisible
        _document = State(initialValue: HostedFeedbackDocument(source: source.wrappedValue))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            composer

            if document.mode == .richText, language != nil {
                TextField(HostedReviewWording.codeLanguage, text: Binding(
                    get: { language ?? "" }, set: { commands.textView?.setLanguage($0) }
                ))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(HostedReviewWording.codeLanguage)
                .disabled(!canEdit || isComposing)
            }
            if let problem = document.problem {
                problemView(problem)
            } else if !document.canUseRichText {
                Text(HostedReviewWording.markdownOnly)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            if document.problem != nil || isComposing {
                Button(HostedReviewWording.discardFeedback) { confirmsDiscard = true }
            }
        }
        .onChange(of: Data(source.utf8)) {
            guard !isComposing else { return }
            if document.receive(source) { language = nil }
            updateSubmissionGate()
        }
        .alert(HostedReviewWording.discardFeedbackPrompt, isPresented: $confirmsDiscard) {
            Button(HostedReviewWording.cancel, role: .cancel) {}
            Button(HostedReviewWording.discardFeedbackConfirm, role: .destructive) {
                commands.textView?.cancelComposition()
                document.reload(source)
                language = nil
                isComposing = false
                updateSubmissionGate()
            }
        }
        .alert(HostedFeedbackFormattingWording.link, isPresented: $showsLink) {
            if linkNeedsLabel {
                TextField(HostedFeedbackFormattingWording.linkLabel, text: $linkLabel)
            }
            TextField(HostedFeedbackFormattingWording.linkAddress, text: $linkDestination)
            Button(HostedReviewWording.cancel, role: .cancel) {}
            Button(HostedFeedbackFormattingWording.applyLink) {
                commands.textView?.format(.link(destination: linkDestination, label: linkLabel))
            }
            .disabled(HostedFeedbackMarkdown.linkDestination(linkDestination) == nil
                || (linkNeedsLabel && linkLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
    }

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return VStack(spacing: 0) {
            toolbar
            Divider()
            HostedFeedbackTextArea(text: document.text, mode: document.mode, title: title, enabled: isEnabled && canEdit,
                focusesOnOpen: focusesOnOpen, isPaneVisible: isPaneVisible, commands: commands,
                edited: { text in
                    document.edit(text, read: { source }, write: { source = $0 })
                    updateSubmissionGate()
                },
                selectedLanguage: { language = $0 }, composing: { active in
                    isComposing = active
                    if !active, document.receive(source) { language = nil }
                    updateSubmissionGate()
                })
                .frame(height: height)
                .overlay(alignment: .topLeading) {
                    if document.text.length == 0, !isComposing {
                        Text(prompt)
                            .font(.system(size: NSFont.systemFontSize))
                            .foregroundStyle(Color(nsColor: .placeholderTextColor))
                            .padding(.leading, HostedFeedbackTextView.writingInset.width + HostedFeedbackTextView.linePadding)
                            .padding(.top, HostedFeedbackTextView.writingInset.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(shape)
        .overlay { shape.strokeBorder(.quaternary).allowsHitTesting(false) }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                formatButtons
                Spacer(minLength: 6)
                modeMenu
            }
            VStack(alignment: .leading, spacing: 2) {
                formatButtons
                modeMenu.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.3))
    }

    @ViewBuilder private var formatButtons: some View {
        if document.mode == .richText {
            HStack(spacing: 2) {
                formatButton(HostedReviewWording.inlineCode, icon: "chevron.left.forwardslash.chevron.right", command: .inlineCode)
                formatButton(HostedReviewWording.codeBlock, icon: "curlybraces", command: .codeBlock)
                formatButton(HostedReviewWording.bold, icon: "bold", command: .bold)
                formatButton(HostedReviewWording.italic, icon: "italic", command: .italic)
                formatMenu
            }
            .buttonStyle(.borderless)
            .disabled(!canEdit || isComposing)
            .fixedSize()
        }
    }

    private var formatMenu: some View {
        Menu {
            Menu(HostedFeedbackFormattingWording.heading) {
                ForEach(1...6, id: \.self) { level in
                    Button(HostedFeedbackFormattingWording.heading(level)) { commands.textView?.format(.heading(level)) }
                }
            }
            Button(HostedFeedbackFormattingWording.paragraph) { commands.textView?.format(.paragraph) }
            Divider()
            Button(HostedFeedbackFormattingWording.bullets) { commands.textView?.format(.list(ordered: false)) }
            Button(HostedFeedbackFormattingWording.numbered) { commands.textView?.format(.list(ordered: true)) }
            Button(HostedFeedbackFormattingWording.quote) { commands.textView?.format(.quote) }
            Divider()
            Button(HostedFeedbackFormattingWording.link) {
                guard let view = commands.textView, let link = view.linkSelection else { return }
                linkDestination = link.destination ?? ""
                linkLabel = ""
                linkNeedsLabel = link.range.length == 0
                showsLink = true
            }
            Button(HostedFeedbackFormattingWording.removeLink) { commands.textView?.format(.removeLink) }
        } label: {
            Label(HostedFeedbackFormattingWording.format, systemImage: "textformat")
                .labelStyle(.iconOnly)
                .font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(HostedFeedbackFormattingWording.format)
        .accessibilityLabel(HostedFeedbackFormattingWording.format)
    }

    private var modeMenu: some View {
        let modeName = document.mode == .richText ? HostedReviewWording.richText : HostedReviewWording.markdown
        return Menu {
            Picker(HostedReviewWording.feedbackFormat, selection: Binding(get: { document.mode }, set: selectMode)) {
                Text(HostedReviewWording.richText).tag(HostedFeedbackDocument.Mode.richText)
                    .disabled(!document.canUseRichText)
                Text(HostedReviewWording.markdown).tag(HostedFeedbackDocument.Mode.markdown)
                    .disabled(!document.canUseMarkdown)
            }
            .labelsHidden()
            .pickerStyle(.inline)
        } label: {
            Text(modeName)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(HostedReviewWording.feedbackFormat)
        .accessibilityLabel(HostedReviewWording.feedbackFormat)
        .accessibilityValue(modeName)
        .disabled(isComposing)
    }

    private func updateSubmissionGate() {
        blocksSubmission = isComposing || document.problem != nil
    }

    private func selectMode(_ mode: HostedFeedbackDocument.Mode) {
        guard !isComposing, mode != document.mode else { return }
        if document.selectMode(mode) {
            document.publish(read: { source }, write: { source = $0 })
            updateSubmissionGate()
        }
        language = nil
        commands.textView?.focusEditor()
    }

    private func formatButton(_ title: String, icon: String, command: HostedFeedbackTextView.Command) -> some View {
        Button { commands.textView?.format(command) } label: {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .help(title)
    }

    @ViewBuilder private func problemView(_ problem: HostedFeedbackDocument.Problem) -> some View {
        Text(problem == .format && document.canUseMarkdown ? HostedReviewWording.finishInMarkdown : problem.wording)
            .foregroundStyle(.red)
            .font(.callout)
        if problem == .writeRefused {
            Button(HostedReviewWording.retryFeedbackSave) {
                document.publish(read: { source }, write: { source = $0 })
                updateSubmissionGate()
            }
            .disabled(!canEdit || isComposing)
        }
    }
}

private enum HostedFeedbackFormattingWording {
    static let format = "Format"
    static let heading = "Heading"
    static func heading(_ level: Int) -> String { "Heading \(level)" }
    static let paragraph = "Paragraph"
    static let bullets = "Bulleted List"
    static let numbered = "Numbered List"
    static let quote = "Block Quote"
    static let link = "Link"
    static let linkLabel = "Link text"
    static let linkAddress = "HTTP or HTTPS address"
    static let applyLink = "Apply Link"
    static let removeLink = "Remove Link"
}

@MainActor
@Observable
final class HostedFeedbackDocument {
    enum Mode: Hashable { case richText, markdown }
    enum Problem {
        case format, writeRefused, sourceChanged

        var wording: String {
            switch self {
            case .format: HostedReviewWording.invalidFeedbackFormat
            case .writeRefused: HostedReviewWording.feedbackSaveRefused
            case .sourceChanged: HostedReviewWording.feedbackSourceChanged
            }
        }
    }

    private var source: String
    private var richBaseline: (visible: String, blocks: [HostedFeedbackMarkdown.Block], source: String)?
    private(set) var mode: Mode = .richText
    private(set) var text = NSAttributedString()
    private(set) var problem: Problem?

    init(source: String) {
        self.source = source
        reload(source)
    }

    var canUseRichText: Bool {
        mode == .richText || HostedFeedbackMarkdown.parse(text.string) != nil
    }

    var canUseMarkdown: Bool {
        mode == .markdown || problem != .format || markdownRecovery != nil
    }

    /// Return true when an explicit switch to Markdown recovers a pending edit as source.
    @discardableResult
    func selectMode(_ mode: Mode) -> Bool {
        guard mode != self.mode else { return false }
        if let markdown = problem == nil ? source : candidate {
            show(markdown, preferred: mode)
            return false
        }
        guard mode == .markdown, let markdownRecovery else { return false }
        show(markdownRecovery, preferred: .markdown)
        return true
    }

    func edit(_ text: NSAttributedString, read: () -> String, write: (String) -> Void) {
        self.text = text
        publish(read: read, write: write)
    }

    /// A summary's binding persists through the session and can reject a write.
    func publish(read: () -> String, write: (String) -> Void) {
        guard let candidate else { problem = .format; return }
        let current = read()
        if !current.utf8.elementsEqual(candidate.utf8) {
            guard current.utf8.elementsEqual(source.utf8) else { problem = .sourceChanged; return }
            write(candidate)
        }
        let saved = read()
        if saved.utf8.elementsEqual(candidate.utf8) {
            source = saved
            problem = nil
        } else {
            problem = saved.utf8.elementsEqual(source.utf8) ? .writeRefused : .sourceChanged
        }
    }

    @discardableResult
    func receive(_ source: String) -> Bool {
        guard !self.source.utf8.elementsEqual(source.utf8) else { return false }
        if problem == nil {
            reload(source)
            return true
        } else if let candidate, candidate.utf8.elementsEqual(source.utf8) {
            self.source = source
            problem = nil
        } else if problem != .format {
            problem = .sourceChanged
        }
        return false
    }

    func reload(_ source: String) {
        self.source = source
        problem = nil
        show(source, preferred: mode)
    }

    private var candidate: String? {
        if mode == .markdown { return text.string }
        guard let blocks = HostedFeedbackMarkup.blocks(in: text) else { return nil }
        // Native undo can add layout attributes to the same text and formatting.
        if let richBaseline, blocks == richBaseline.blocks, text.string.utf8.elementsEqual(richBaseline.visible.utf8) {
            return richBaseline.source
        }
        return HostedFeedbackMarkdown.serialize(blocks)
    }

    private var markdownRecovery: String? {
        if HostedFeedbackMarkup.isPlain(text) { return text.string }
        guard let blocks = HostedFeedbackMarkup.blocks(in: text) else { return nil }
        return HostedFeedbackMarkdown.draftSource(blocks)
    }

    private func show(_ markdown: String, preferred: Mode) {
        if preferred == .richText, let blocks = HostedFeedbackMarkdown.parse(markdown) {
            mode = .richText
            text = HostedFeedbackMarkup.attributed(blocks)
            richBaseline = (text.string, blocks, markdown)
        } else {
            mode = .markdown
            text = NSAttributedString(string: markdown, attributes: HostedFeedbackMarkup.attributes(.plain))
            richBaseline = nil
        }
    }
}

private struct HostedFeedbackTextArea: NSViewRepresentable {
    let text: NSAttributedString
    let mode: HostedFeedbackDocument.Mode
    let title: String
    let enabled: Bool
    let focusesOnOpen: Bool
    let isPaneVisible: Bool?
    let commands: HostedFeedbackCommands
    let edited: (NSAttributedString) -> Void
    let selectedLanguage: (String?) -> Void
    let composing: (Bool) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = HostedFeedbackTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? HostedFeedbackTextView {
            view.configure(focusesOnOpen: focusesOnOpen)
            commands.textView = view
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? HostedFeedbackTextView else { return }
        view.setAccessibilityLabel(title)
        if let isPaneVisible {
            view.keepsMarkedText = true
            if !isPaneVisible, view.window?.firstResponder === view {
                view.window?.makeFirstResponder(nil)
            }
            scroll.isHidden = !isPaneVisible
        }
        view.isEditable = enabled
        view.edited = edited
        view.selectedLanguage = selectedLanguage
        view.composing = composing
        view.show(text, mode: mode)
    }
}

@MainActor
private final class HostedFeedbackCommands {
    weak var textView: HostedFeedbackTextView?
}

@MainActor
final class HostedFeedbackTextView: NSTextView, NSTextViewDelegate {
    enum Command: Equatable {
        case bold, italic, inlineCode, codeBlock, paragraph, heading(Int), list(ordered: Bool), quote
        case link(destination: String, label: String), removeLink
    }

    static let writingInset = NSSize(width: 5, height: 7)
    static let linePadding: CGFloat = 5

    var edited: ((NSAttributedString) -> Void)?
    var selectedLanguage: ((String?) -> Void)?
    var composing: ((Bool) -> Void)?

    var keepsMarkedText = false
    private var focusesOnOpen = false
    private var isReplacingDocument = false
    private var inputDepth = 0
    private var beforeComposition: NSAttributedString?
    private var mode: HostedFeedbackDocument.Mode = .richText
    private let localUndo = UndoManager()

    override var undoManager: UndoManager? { localUndo }
    override var acceptsFirstResponder: Bool { !isHiddenOrHasHiddenAncestor && super.acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool {
        !isHiddenOrHasHiddenAncestor && super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        if keepsMarkedText, hasMarkedText() { return false }
        return super.resignFirstResponder()
    }

    func configure(focusesOnOpen: Bool) {
        self.focusesOnOpen = focusesOnOpen
        delegate = self
        isRichText = true
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        textContainer?.widthTracksTextView = true
        textContainerInset = Self.writingInset
        textContainer?.lineFragmentPadding = Self.linePadding
        textContentStorage?.includesTextListMarkers = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        smartInsertDeleteEnabled = false
        usesFontPanel = false
        usesRuler = false
        typingAttributes = HostedFeedbackMarkup.attributes(.plain)
        NotificationCenter.default.addObserver(self, selector: #selector(undoStateChanged),
            name: .NSUndoManagerDidUndoChange, object: localUndo)
        NotificationCenter.default.addObserver(self, selector: #selector(undoStateChanged),
            name: .NSUndoManagerDidRedoChange, object: localUndo)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusesOnOpen, window != nil else { return }
        focusesOnOpen = false
        Task { @MainActor [weak self] in
            self?.focusEditor()
        }
    }

    func focusEditor() {
        window?.makeFirstResponder(self)
    }

    // Paste and drops supply text only. All visual attributes come from this editor.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func insertTab(_ sender: Any?) {
        if codeAtSelection != nil {
            insertText("\t", replacementRange: selectedRange())
        } else {
            super.insertTab(sender)
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if beforeComposition == nil {
            beforeComposition = NSAttributedString(attributedString: attributedString())
            composing?(true)
        }
        inputDepth += 1
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        inputDepth -= 1
        finishCompositionIfNeeded()
    }

    override func unmarkText() {
        inputDepth += 1
        super.unmarkText()
        inputDepth -= 1
        finishCompositionIfNeeded()
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if let inserted = insertString as? String, inserted == " ", applyHeadingShortcut(replacementRange) { return }
        inputDepth += 1
        super.insertText(insertString, replacementRange: replacementRange)
        inputDepth -= 1
        finishCompositionIfNeeded()
    }

    override func insertNewline(_ sender: Any?) {
        guard canFormat, let storage = textStorage, codeAtSelection == nil else {
            super.insertNewline(sender)
            return
        }
        let selection = selectedRange()
        let line = HostedFeedbackMarkup.line(in: storage, at: selection.location)
        let block = HostedFeedbackMarkup.context(in: storage, at: line.location)
        let body = HostedFeedbackMarkup.body(of: line, in: storage)
        guard !block.isPlain, NSMaxRange(selection) <= NSMaxRange(body) else {
            super.insertNewline(sender)
            return
        }
        if body.length == 0 {
            leaveEmptyBlock(block, at: line)
            return
        }
        let next: HostedFeedbackBlock
        if case .heading = block.kind { next = HostedFeedbackBlock(quoteDepth: block.quoteDepth) } else { next = block }
        let before = NSRange(location: line.location, length: selection.location - line.location)
        let after = NSRange(location: NSMaxRange(selection), length: NSMaxRange(body) - NSMaxRange(selection))
        let replacement = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: before))
        replacement.append(HostedFeedbackMarkup.lineBreak(in: block))
        replacement.append(HostedFeedbackMarkup.styled(storage.attributedSubstring(from: after), as: next))
        if line.length != body.length || (after.length == 0 && !next.isPlain) {
            replacement.append(HostedFeedbackMarkup.lineBreak(in: next))
        }
        replace(line, with: replacement, selection: NSRange(location: selection.location + 1, length: 0))
    }

    override func deleteBackward(_ sender: Any?) {
        if canFormat, codeAtSelection == nil, let storage = textStorage, selectedRange().length == 0 {
            let line = HostedFeedbackMarkup.line(in: storage, at: selectedRange().location)
            let block = HostedFeedbackMarkup.context(in: storage, at: line.location)
            if !block.isPlain, line.location == selectedRange().location,
               HostedFeedbackMarkup.body(of: line, in: storage).length == 0 {
                leaveEmptyBlock(block, at: line)
                return
            }
        }
        super.deleteBackward(sender)
    }

    private func leaveEmptyBlock(_ block: HostedFeedbackBlock, at line: NSRange) {
        let depth = block.kind == .prose ? max(0, block.quoteDepth - 1) : block.quoteDepth
        let replacement = HostedFeedbackMarkup.lineBreak(in: HostedFeedbackBlock(quoteDepth: depth))
        replace(line, with: replacement, selection: NSRange(location: line.location, length: 0))
    }

    private func applyHeadingShortcut(_ replacementRange: NSRange) -> Bool {
        guard canFormat, beforeComposition == nil, codeAtSelection == nil, let storage = textStorage else { return false }
        let selection = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        guard selection.length == 0 else { return false }
        let line = HostedFeedbackMarkup.line(in: storage, at: selection.location)
        let block = HostedFeedbackMarkup.context(in: storage, at: line.location)
        guard block.kind == .prose else { return false }
        let prefix = NSRange(location: line.location, length: selection.location - line.location)
        guard (1...6).contains(prefix.length),
              (storage.string as NSString).substring(with: prefix).utf8.allSatisfy({ $0 == 35 }),
              HostedFeedbackMarkup.isPlain(storage.attributedSubstring(from: prefix), ignoringBlock: true)
        else { return false }
        let heading = HostedFeedbackBlock(.heading(prefix.length), quoteDepth: block.quoteDepth)
        let body = NSRange(location: selection.location, length: NSMaxRange(line) - selection.location)
        let replacement = body.length == 0 ? HostedFeedbackMarkup.lineBreak(in: heading)
            : HostedFeedbackMarkup.styled(storage.attributedSubstring(from: body), as: heading)
        replace(line, with: replacement, selection: NSRange(location: line.location, length: 0))
        return true
    }

    private func finishCompositionIfNeeded() {
        guard inputDepth == 0, !hasMarkedText(), let original = beforeComposition else { return }
        beforeComposition = nil
        let current = attributedString()
        if !original.isEqual(to: current) || !original.string.utf8.elementsEqual(current.string.utf8) { reportEdit() }
        composing?(false)
    }

    func cancelComposition() {
        guard beforeComposition != nil else { return }
        beforeComposition = nil
        isReplacingDocument = true
        inputContext?.discardMarkedText()
        super.unmarkText()
        isReplacingDocument = false
    }

    func show(_ text: NSAttributedString, mode: HostedFeedbackDocument.Mode) {
        guard beforeComposition == nil, let storage = textStorage,
              self.mode != mode || !storage.isEqual(to: text) || !storage.string.utf8.elementsEqual(text.string.utf8)
        else { return }
        isReplacingDocument = true
        defer { isReplacingDocument = false }
        self.mode = mode
        storage.setAttributedString(text)
        setSelectedRange(NSRange(location: 0, length: 0))
        updateTypingAttributes()
        localUndo.removeAllActions()
    }

    func textDidChange(_ notification: Notification) {
        reportEdit()
    }

    // AppKit does not send textDidChange when undo changes only attributes.
    @objc private func undoStateChanged() {
        updateTypingAttributes()
        reportEdit()
    }

    private func reportEdit() {
        guard !isReplacingDocument, beforeComposition == nil, let storage = textStorage else { return }
        edited?(NSAttributedString(attributedString: storage))
        reportSelection()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !isReplacingDocument else { return }
        updateTypingAttributes()
        reportSelection()
    }

    private var canFormat: Bool {
        isEditable && mode == .richText && selectedRanges.count == 1 && !hasMarkedText() && beforeComposition == nil
    }

    func format(_ command: Command) {
        guard canFormat, let storage = textStorage else { return }
        let selection = selectedRange()
        switch command {
        case .codeBlock:
            formatCodeBlock(in: storage, selection: selection)
        case .paragraph, .heading, .list, .quote:
            formatBlocks(command, in: storage, selection: selection)
        case .link(let destination, let label):
            if HostedFeedbackMarkdown.linkDestination(destination) != nil {
                formatLink(destination, label: label, in: storage)
            }
        case .removeLink:
            formatLink(nil, label: "", in: storage)
        case .bold, .italic, .inlineCode:
            if !HostedFeedbackMarkup.containsCode(in: storage, range: selection), codeAtSelection == nil {
                formatInline(command, in: storage, selection: selection)
            }
        }
        focusEditor()
    }

    func setLanguage(_ language: String) {
        guard canFormat, let storage = textStorage, let (code, range) = codeAtSelection,
              language != (code.language ?? "") else { return }
        let replacement = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        replacement.addAttribute(.hostedCode, value: HostedFeedbackCode(language: language.isEmpty ? nil : language),
            range: NSRange(location: 0, length: replacement.length))
        replace(range, with: replacement, selection: selectedRange())
    }

    private func formatInline(_ command: Command, in storage: NSAttributedString, selection: NSRange) {
        if selection.length == 0 {
            let current = HostedFeedbackMarkup.style(in: typingAttributes)
            typingAttributes = HostedFeedbackMarkup.attributes(
                toggling(command, on: current, remove: has(command, current)),
                block: HostedFeedbackMarkup.context(in: typingAttributes),
                link: typingAttributes[.hostedLink] as? String)
            return
        }
        let replacement = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: selection))
        let range = NSRange(location: 0, length: replacement.length)
        var remove = true
        replacement.enumerateAttributes(in: range) { attributes, _, stop in
            if !has(command, HostedFeedbackMarkup.style(in: attributes)) {
                remove = false
                stop.pointee = true
            }
        }
        let original = NSAttributedString(attributedString: replacement)
        original.enumerateAttributes(in: range) { attributes, range, _ in
            let style = toggling(command, on: HostedFeedbackMarkup.style(in: attributes), remove: remove)
            replacement.setAttributes(HostedFeedbackMarkup.attributes(style,
                block: HostedFeedbackMarkup.context(in: attributes), link: attributes[.hostedLink] as? String), range: range)
        }
        replace(selection, with: replacement, selection: selection)
    }

    private func formatBlocks(_ command: Command, in storage: NSAttributedString, selection: NSRange) {
        let start = HostedFeedbackMarkup.line(in: storage, at: selection.location)
        let last = HostedFeedbackMarkup.line(in: storage, at: max(selection.location, NSMaxRange(selection) - 1))
        let range = NSUnionRange(start, last)
        guard !HostedFeedbackMarkup.containsCode(in: storage, range: range), codeAtSelection == nil else { return }
        let first = HostedFeedbackMarkup.context(in: storage, at: start.location)
        let replacement = NSMutableAttributedString()
        var lastContext: HostedFeedbackBlock?
        var line = start
        while true {
            let old = HostedFeedbackMarkup.context(in: storage, at: line.location)
            let block: HostedFeedbackBlock
            switch command {
            case .paragraph:
                block = .plain
            case .heading(let level):
                block = HostedFeedbackBlock(.heading(level), quoteDepth: old.quoteDepth)
            case .list(let ordered):
                if let lastContext, lastContext.quoteDepth == old.quoteDepth {
                    block = lastContext
                } else {
                    block = HostedFeedbackBlock(.list(ordered ? 1 : nil), quoteDepth: old.quoteDepth)
                }
            case .quote:
                let depth = first.quoteDepth > 0 ? max(0, old.quoteDepth - 1) : max(1, old.quoteDepth)
                block = HostedFeedbackBlock(old.kind, quoteDepth: depth, list: old.textList)
            default:
                return
            }
            if line.length == 0, !block.isPlain {
                replacement.append(HostedFeedbackMarkup.lineBreak(in: block))
            } else {
                replacement.append(HostedFeedbackMarkup.styled(storage.attributedSubstring(from: line), as: block))
            }
            if line == last { break }
            lastContext = block
            line = HostedFeedbackMarkup.line(in: storage, at: NSMaxRange(line))
        }
        replace(range, with: replacement, selection: selection)
    }

    var linkSelection: (range: NSRange, destination: String?)? {
        guard canFormat, let storage = textStorage, codeAtSelection == nil else { return nil }
        let selection = selectedRange()
        let line = HostedFeedbackMarkup.line(in: storage, at: selection.location)
        let body = HostedFeedbackMarkup.body(of: line, in: storage)
        guard NSMaxRange(selection) <= NSMaxRange(body),
              !HostedFeedbackMarkup.containsCode(in: storage, range: selection) else { return nil }
        if body.length == 0 { return (selection, nil) }
        var effective = NSRange()
        let index = min(selection.location, NSMaxRange(body) - 1)
        let destination = storage.attribute(.hostedLink, at: index, longestEffectiveRange: &effective, in: body) as? String
        guard selection.length == 0, destination != nil else { return (selection, destination) }
        return (effective, destination)
    }

    private func formatLink(_ destination: String?, label: String, in storage: NSAttributedString) {
        guard let selection = linkSelection else { return }
        let range = selection.range
        let replacement: NSAttributedString
        if range.length == 0 {
            guard let destination, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !label.unicodeScalars.contains(where: CharacterSet.newlines.contains) else { return }
            replacement = NSAttributedString(string: label, attributes: HostedFeedbackMarkup.attributes(.plain,
                block: HostedFeedbackMarkup.context(in: typingAttributes), link: destination))
        } else {
            let original = storage.attributedSubstring(from: range)
            let updated = NSMutableAttributedString(attributedString: original)
            original.enumerateAttributes(in: NSRange(location: 0, length: range.length)) { attributes, range, _ in
                updated.setAttributes(HostedFeedbackMarkup.attributes(HostedFeedbackMarkup.style(in: attributes),
                    block: HostedFeedbackMarkup.context(in: attributes), link: destination), range: range)
            }
            replacement = updated
        }
        replace(range, with: replacement, selection: NSRange(location: range.location, length: replacement.length))
    }

    private func formatCodeBlock(in storage: NSAttributedString, selection: NSRange) {
        if let (_, range) = codeAtSelection {
            let replacement = NSAttributedString(string: storage.attributedSubstring(from: range).string,
                attributes: HostedFeedbackMarkup.attributes(.plain,
                    block: HostedFeedbackMarkup.context(in: storage, at: range.location)))
            replace(range, with: replacement, selection: selection)
            return
        }
        guard !HostedFeedbackMarkup.containsCode(in: storage, range: selection) else { return }
        let line = HostedFeedbackMarkup.line(in: storage, at: selection.location)
        let block = HostedFeedbackMarkup.context(in: storage, at: line.location)
        guard block.isPlain, HostedFeedbackMarkup.isPlain(storage.attributedSubstring(from: selection),
            ignoringInline: true) else { return }
        let raw = storage.string as NSString
        let before = selection.location > 0 && raw.character(at: selection.location - 1) != 10 ? "\n\n" : ""
        let after = NSMaxRange(selection) < raw.length && raw.character(at: NSMaxRange(selection)) != 10 ? "\n" : ""
        let replacement = NSMutableAttributedString(string: before, attributes: HostedFeedbackMarkup.attributes(.plain))
        replacement.append(HostedFeedbackMarkup.code(raw.substring(with: selection), language: nil))
        replacement.append(NSAttributedString(string: after, attributes: HostedFeedbackMarkup.attributes(.plain)))
        replace(selection, with: replacement,
            selection: NSRange(location: selection.location + before.utf16.count, length: selection.length))
    }

    private func replace(_ range: NSRange, with replacement: NSAttributedString, selection: NSRange) {
        guard let storage = textStorage else { return }
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: replacement.string) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        setSelectedRange(selection)
        updateTypingAttributes()
        didChangeText()
        breakUndoCoalescing()
    }

    private var codeAtSelection: (HostedFeedbackCode, NSRange)? {
        guard mode == .richText, let storage = textStorage else { return nil }
        let selection = selectedRange()
        guard selection.location < storage.length else { return nil }
        var range = NSRange()
        guard let code = storage.attribute(.hostedCode, at: selection.location,
            longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) as? HostedFeedbackCode,
            NSMaxRange(selection) <= NSMaxRange(range) else { return nil }
        return (code, range)
    }

    private func reportSelection() {
        selectedLanguage?(codeAtSelection.map { $0.0.language ?? "" })
    }

    private func updateTypingAttributes() {
        guard selectedRange().length == 0 else { return }
        if let (code, _) = codeAtSelection {
            let block = textStorage.map { HostedFeedbackMarkup.context(in: $0, at: selectedRange().location) } ?? .plain
            typingAttributes = HostedFeedbackMarkup.attributes(code, block: block)
        } else if mode == .markdown {
            typingAttributes = HostedFeedbackMarkup.attributes(.plain)
        } else if let storage = textStorage {
            let location = selectedRange().location
            let line = HostedFeedbackMarkup.line(in: storage, at: location)
            let block = HostedFeedbackMarkup.context(in: storage, at: line.location)
            let style = typingAttributes[.hostedCode] == nil ? HostedFeedbackMarkup.style(in: typingAttributes) : .plain
            let link = location < NSMaxRange(HostedFeedbackMarkup.body(of: line, in: storage))
                ? storage.attribute(.hostedLink, at: location, effectiveRange: nil) as? String : nil
            typingAttributes = HostedFeedbackMarkup.attributes(style, block: block, link: link)
        }
    }

    private func has(_ command: Command, _ style: HostedFeedbackMarkdown.Style) -> Bool {
        switch command {
        case .bold: style == .bold || style == .boldItalic
        case .italic: style == .italic || style == .boldItalic
        case .inlineCode: style == .inlineCode
        default: false
        }
    }

    private func toggling(_ command: Command, on style: HostedFeedbackMarkdown.Style, remove: Bool)
        -> HostedFeedbackMarkdown.Style {
        if command == .inlineCode { return remove ? .plain : .inlineCode }
        let bold = command == .bold ? !remove : has(.bold, style)
        let italic = command == .italic ? !remove : has(.italic, style)
        switch (bold, italic) {
        case (true, true): return .boldItalic
        case (true, false): return .bold
        case (false, true): return .italic
        case (false, false): return .plain
        }
    }
}

private final class HostedFeedbackCode: NSObject {
    let language: String?

    init(language: String?) {
        self.language = language
    }
}

/// Carries the Markdown meaning independently of visual attributes added by TextKit.
@MainActor
private final class HostedFeedbackBlock: NSObject {
    enum Kind: Equatable {
        case prose
        case heading(Int)
        case list(Int?)
    }

    static let plain = HostedFeedbackBlock()
    let kind: Kind
    let quoteDepth: Int
    let textList: NSTextList?

    init(_ kind: Kind = .prose, quoteDepth: Int = 0, list: NSTextList? = nil) {
        self.kind = kind
        self.quoteDepth = quoteDepth
        if case .list(let start) = kind {
            let format: NSTextList.MarkerFormat = start == nil ? .disc : .init(rawValue: "{decimal}.")
            textList = list ?? NSTextList(markerFormat: format, options: [], startingItemNumber: start ?? 1)
        } else {
            textList = nil
        }
    }

    var isPlain: Bool { kind == .prose && quoteDepth == 0 }
}

private extension NSAttributedString.Key {
    static let hostedStyle = Self("Gitter.HostedFeedbackStyle")
    static let hostedCode = Self("Gitter.HostedFeedbackCode")
    static let hostedFenceEnd = Self("Gitter.HostedFeedbackFenceEnd")
    static let hostedBlock = Self("Gitter.HostedFeedbackBlock")
    static let hostedLink = Self("Gitter.HostedFeedbackLink")
}

@MainActor
private enum HostedFeedbackMarkup {
    typealias Block = HostedFeedbackMarkdown.Block
    typealias Span = HostedFeedbackMarkdown.Span
    typealias Style = HostedFeedbackMarkdown.Style

    static func attributed(_ blocks: [Block], quoteDepth: Int = 0) -> NSAttributedString {
        let prose = HostedFeedbackBlock(quoteDepth: quoteDepth)
        let text = NSMutableAttributedString()
        for block in blocks {
            if text.length > 0 {
                let endsLine = (text.string as NSString).character(at: text.length - 1) == 10
                text.append(NSAttributedString(string: endsLine ? "\n" : "\n\n", attributes: attributes(.plain, block: prose)))
            }
            switch block {
            case .prose(let spans):
                text.append(attributed(spans, as: prose))
            case .heading(let level, let spans):
                let heading = HostedFeedbackBlock(.heading(level), quoteDepth: quoteDepth)
                text.append(spans.isEmpty ? lineBreak(in: heading) : attributed(spans, as: heading))
            case .list(let start, let items):
                let list = HostedFeedbackBlock(.list(start), quoteDepth: quoteDepth)
                for (index, spans) in items.enumerated() {
                    text.append(attributed(spans, as: list))
                    if index + 1 < items.count || spans.isEmpty { text.append(lineBreak(in: list)) }
                }
            case .quote(let nested):
                if nested.isEmpty {
                    text.append(lineBreak(in: HostedFeedbackBlock(quoteDepth: quoteDepth + 1)))
                } else {
                    text.append(attributed(nested, quoteDepth: quoteDepth + 1))
                }
            case .codeBlock(let content, let language):
                text.append(code(content, language: language, block: prose))
            }
        }
        return text
    }

    private static func attributed(_ spans: [Span], as block: HostedFeedbackBlock) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for span in spans {
            text.append(NSAttributedString(string: span.text, attributes: attributes(span.style, block: block, link: span.link)))
        }
        return text
    }

    static func styled(_ text: NSAttributedString, as block: HostedFeedbackBlock) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { original, range, _ in
            result.setAttributes(attributes(style(in: original), block: block, link: original[.hostedLink] as? String),
                range: range)
        }
        return result
    }

    static func lineBreak(in block: HostedFeedbackBlock) -> NSAttributedString {
        NSAttributedString(string: "\n", attributes: attributes(.plain, block: block))
    }

    // The last displayed newline gives empty blocks an insertion point. Its attribute
    // distinguishes it from newlines that belong to the actual code.
    static func code(_ text: String, language: String?, block: HostedFeedbackBlock = .plain) -> NSAttributedString {
        let attributes = attributes(HostedFeedbackCode(language: language), block: block)
        let result = NSMutableAttributedString(string: text, attributes: attributes)
        var boundary = attributes
        boundary[.hostedFenceEnd] = true
        result.append(NSAttributedString(string: "\n", attributes: boundary))
        return result
    }

    static func attributes(_ code: HostedFeedbackCode, block: HostedFeedbackBlock) -> [NSAttributedString.Key: Any] {
        attributes(.inlineCode, block: block).merging([.hostedCode: code]) { _, code in code }
    }

    static func attributes(_ style: Style, block: HostedFeedbackBlock = .plain, link: String? = nil)
        -> [NSAttributedString.Key: Any] {
        var size = NSFont.systemFontSize
        let isHeading: Bool
        if case .heading(let level) = block.kind {
            size += CGFloat(max(2, 12 - level * 2))
            isHeading = true
        } else {
            isHeading = false
        }
        let base = isHeading ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        let font: NSFont
        switch style {
        case .plain: font = base
        case .bold: font = .boldSystemFont(ofSize: size)
        case .italic: font = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        case .boldItalic: font = NSFontManager.shared.convert(.boldSystemFont(ofSize: size), toHaveTrait: .italicFontMask)
        case .inlineCode: font = .monospacedSystemFont(ofSize: size, weight: .regular)
        }
        var result: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        switch style {
        case .plain: break
        case .bold: result[.hostedStyle] = "bold"
        case .italic: result[.hostedStyle] = "italic"
        case .boldItalic: result[.hostedStyle] = "boldItalic"
        case .inlineCode:
            result[.hostedStyle] = "inlineCode"
            result[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.12)
        }
        if !block.isPlain {
            let paragraph = NSMutableParagraphStyle()
            let indent = CGFloat(block.quoteDepth) * 16
            paragraph.firstLineHeadIndent = indent
            paragraph.headIndent = indent
            if let list = block.textList { paragraph.textLists = [list] }
            result[.paragraphStyle] = paragraph
            result[.hostedBlock] = block
            if block.quoteDepth > 0 { result[.foregroundColor] = NSColor.secondaryLabelColor }
        }
        if let link {
            // Keep clicks in the editor as selection. Only the read-only renderer activates URLs.
            result[.hostedLink] = link
            result[.foregroundColor] = NSColor.linkColor
            result[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return result
    }

    static func context(in attributes: [NSAttributedString.Key: Any]) -> HostedFeedbackBlock {
        attributes[.hostedBlock] as? HostedFeedbackBlock ?? .plain
    }

    static func context(in text: NSAttributedString, at location: Int) -> HostedFeedbackBlock {
        guard location < text.length else { return .plain }
        return text.attribute(.hostedBlock, at: location, effectiveRange: nil) as? HostedFeedbackBlock ?? .plain
    }

    static func line(in text: NSAttributedString, at location: Int) -> NSRange {
        (text.string as NSString).lineRange(for: NSRange(location: location, length: 0))
    }

    static func body(of line: NSRange, in text: NSAttributedString) -> NSRange {
        let raw = text.string as NSString
        if line.length > 0, raw.character(at: NSMaxRange(line) - 1) == 10 {
            return NSRange(location: line.location, length: line.length - 1)
        }
        return line
    }

    static func style(in attributes: [NSAttributedString.Key: Any]) -> Style {
        switch attributes[.hostedStyle] as? String {
        case "bold": .bold
        case "italic": .italic
        case "boldItalic": .boldItalic
        case "inlineCode": .inlineCode
        default: .plain
        }
    }

    static func containsCode(in text: NSAttributedString, range: NSRange) -> Bool {
        guard range.length > 0 else { return false }
        var hasCode = false
        text.enumerateAttribute(.hostedCode, in: range) { code, _, stop in
            if code != nil { hasCode = true; stop.pointee = true }
        }
        return hasCode
    }

    static func isPlain(_ text: NSAttributedString, ignoringBlock: Bool = false, ignoringInline: Bool = false) -> Bool {
        var plain = true
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            if attributes[.hostedCode] != nil || (!ignoringBlock && !context(in: attributes).isPlain)
                || (!ignoringInline && (style(in: attributes) != .plain || attributes[.hostedLink] != nil)) {
                plain = false
                stop.pointee = true
            }
        }
        return plain
    }

    private struct Row {
        let block: HostedFeedbackBlock
        let content: NSRange
        var code: HostedFeedbackCode?
    }

    static func blocks(in text: NSAttributedString) -> [Block]? {
        var rows: [Row] = []
        var valid = true
        let raw = text.string as NSString
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.hostedCode, in: whole) { value, range, stop in
            if let code = value as? HostedFeedbackCode {
                var content = range
                let last = NSMaxRange(range) - 1
                if raw.character(at: last) == 10, text.attribute(.hostedFenceEnd, at: last, effectiveRange: nil) != nil {
                    content.length -= 1
                }
                let startsLine = range.location == 0 || raw.character(at: range.location - 1) == 10
                let endsLine = NSMaxRange(range) == raw.length || raw.character(at: last) == 10
                    || raw.character(at: NSMaxRange(range)) == 10
                guard startsLine, endsLine else { valid = false; stop.pointee = true; return }
                rows.append(Row(block: context(in: text, at: range.location), content: content, code: code))
            } else {
                var location = range.location
                while location < NSMaxRange(range) {
                    let line = NSIntersectionRange(raw.lineRange(for: NSRange(location: location, length: 0)), range)
                    let content = body(of: line, in: text)
                    rows.append(Row(block: context(in: text, at: location), content: content))
                    location = NSMaxRange(line)
                }
            }
        }
        return valid ? blocks(for: rows[...], in: text, raw: raw, quoteDepth: 0) : nil
    }

    private static func blocks(for rows: ArraySlice<Row>, in text: NSAttributedString, raw: NSString,
                               quoteDepth: Int) -> [Block] {
        var result: [Block] = []
        var remaining = rows
        while let row = remaining.first {
            if row.block.quoteDepth > quoteDepth {
                let nested = remaining.prefix { $0.block.quoteDepth > quoteDepth }
                result.append(.quote(blocks(for: nested, in: text, raw: raw, quoteDepth: quoteDepth + 1)))
                remaining = remaining.dropFirst(nested.count)
            } else if let code = row.code {
                result.append(.codeBlock(text: raw.substring(with: row.content), language: code.language))
                remaining.removeFirst()
            } else {
                switch row.block.kind {
                case .heading(let level):
                    result.append(.heading(level: level, spans: spans(in: text, raw: raw, range: row.content)))
                    remaining.removeFirst()
                case .list(let start):
                    let items = remaining.prefix { $0.code == nil && $0.block.kind == row.block.kind
                        && $0.block.quoteDepth == quoteDepth }
                    result.append(.list(orderedStart: start, items: items.map { spans(in: text, raw: raw, range: $0.content) }))
                    remaining = remaining.dropFirst(items.count)
                case .prose:
                    guard row.content.length > 0 else { remaining.removeFirst(); continue }
                    let paragraph = remaining.prefix { $0.code == nil && $0.block.kind == .prose
                        && $0.block.quoteDepth == quoteDepth && $0.content.length > 0 }
                    let content = NSUnionRange(row.content, paragraph.last?.content ?? row.content)
                    result.append(.prose(spans(in: text, raw: raw, range: content)))
                    remaining = remaining.dropFirst(paragraph.count)
                }
            }
        }
        return result
    }

    private static func spans(in text: NSAttributedString, raw: NSString, range: NSRange) -> [Span] {
        var spans: [Span] = []
        text.enumerateAttributes(in: range) { attributes, range, _ in
            let style = style(in: attributes)
            let link = attributes[.hostedLink] as? String
            let value = raw.substring(with: range)
            if let last = spans.last, last.style == style, last.link?.utf8.elementsEqual(link?.utf8 ?? "".utf8)
                ?? (link == nil) {
                spans[spans.count - 1].text += value
            } else {
                spans.append(Span(text: value, style: style, link: link))
            }
        }
        return spans
    }
}

struct HostedFeedbackText: View {
    let source: String

    var body: some View {
        if let blocks = HostedFeedbackMarkdown.parse(source) {
            HostedFeedbackBlocks(blocks: blocks)
        } else {
            Text(verbatim: source).textSelection(.enabled)
        }
    }
}

struct HostedDiscussionText: View {
    let source: String

    var body: some View {
        HostedFeedbackBlocks(blocks: HostedFeedbackMarkdown.discussionBlocks(source))
    }
}

private struct HostedFeedbackBlocks: View {
    let blocks: [HostedFeedbackMarkdown.Block]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { item in
                switch item.element {
                case .prose(let spans):
                    Text(attributed(spans)).textSelection(.enabled)
                case .heading(let level, let spans):
                    Text(attributed(spans))
                        .font(headingFont(level))
                        .accessibilityAddTraits(.isHeader)
                        .textSelection(.enabled)
                case .list(let start, let items):
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(items.enumerated()), id: \.offset) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: start.map { "\($0 + item.offset)." } ?? "•")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(attributed(item.element)).textSelection(.enabled)
                            }
                        }
                    }
                    .padding(.leading, 6)
                case .quote(let blocks):
                    HostedFeedbackBlocks(blocks: blocks)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 10)
                        .frame(minHeight: 14, alignment: .leading)
                        .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 2) }
                case .codeBlock(let text, let language):
                    VStack(alignment: .leading, spacing: 4) {
                        if let language {
                            Text(verbatim: language).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(verbatim: text).font(.body.monospaced()).textSelection(.enabled)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: .rect(cornerRadius: 4))
                }
            }
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        default: .headline
        }
    }

    private func attributed(_ spans: [HostedFeedbackMarkdown.Span]) -> AttributedString {
        var paragraph = AttributedString()
        for span in spans {
            var text = AttributedString(span.text)
            switch span.style {
            case .plain: break
            case .bold: text.inlinePresentationIntent = .stronglyEmphasized
            case .italic: text.inlinePresentationIntent = .emphasized
            case .boldItalic: text.inlinePresentationIntent = [.stronglyEmphasized, .emphasized]
            case .inlineCode: text.font = .body.monospaced()
            }
            if let link = span.link { text.link = HostedFeedbackMarkdown.linkDestination(link) }
            paragraph.append(text)
        }
        return paragraph
    }
}
