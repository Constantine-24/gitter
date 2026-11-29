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
    @Environment(\.isEnabled) private var isEnabled
    @State private var document: HostedFeedbackDocument
    @State private var commands = HostedFeedbackCommands()
    @State private var language: String?
    @State private var isComposing = false
    @State private var confirmsDiscard = false

    init(source: Binding<String>, blocksSubmission: Binding<Bool>, title: String, prompt: String, height: CGFloat,
         canEdit: Bool = true, focusesOnOpen: Bool = false) {
        _source = source
        _blocksSubmission = blocksSubmission
        self.title = title
        self.prompt = prompt
        self.height = height
        self.canEdit = canEdit
        self.focusesOnOpen = focusesOnOpen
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
    }

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return VStack(spacing: 0) {
            toolbar
            Divider()
            HostedFeedbackTextArea(text: document.text, mode: document.mode, title: title, enabled: isEnabled && canEdit,
                focusesOnOpen: focusesOnOpen, commands: commands,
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
            }
            .buttonStyle(.borderless)
            .disabled(!canEdit || isComposing)
            .fixedSize()
        }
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
        mode == .markdown || problem != .format || HostedFeedbackMarkup.isPlain(text)
    }

    /// Return true when an explicit switch to Markdown takes a pending plain edit as source.
    @discardableResult
    func selectMode(_ mode: Mode) -> Bool {
        guard mode != self.mode else { return false }
        if let markdown = problem == nil ? source : candidate {
            show(markdown, preferred: mode)
            return false
        }
        guard mode == .markdown, HostedFeedbackMarkup.isPlain(text) else { return false }
        show(text.string, preferred: .markdown)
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
    enum Command { case bold, italic, inlineCode, codeBlock }

    static let writingInset = NSSize(width: 5, height: 7)
    static let linePadding: CGFloat = 5

    var edited: ((NSAttributedString) -> Void)?
    var selectedLanguage: ((String?) -> Void)?
    var composing: ((Bool) -> Void)?

    private var focusesOnOpen = false
    private var isReplacingDocument = false
    private var inputDepth = 0
    private var beforeComposition: NSAttributedString?
    private var mode: HostedFeedbackDocument.Mode = .richText
    private let localUndo = UndoManager()

    override var undoManager: UndoManager? { localUndo }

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
        inputDepth += 1
        super.insertText(insertString, replacementRange: replacementRange)
        inputDepth -= 1
        finishCompositionIfNeeded()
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

    func format(_ command: Command) {
        guard isEditable, mode == .richText, selectedRanges.count == 1,
              !hasMarkedText(), let storage = textStorage else { return }
        let selection = selectedRange()
        if command == .codeBlock {
            formatCodeBlock(in: storage, selection: selection)
        } else if !HostedFeedbackMarkup.containsCode(in: storage, range: selection), codeAtSelection == nil {
            formatInline(command, in: storage, selection: selection)
        }
        focusEditor()
    }

    func setLanguage(_ language: String) {
        guard isEditable, let storage = textStorage, let (code, range) = codeAtSelection,
              language != (code.language ?? "") else { return }
        let replacement = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        replacement.addAttribute(.hostedCode, value: HostedFeedbackCode(language: language.isEmpty ? nil : language),
            range: NSRange(location: 0, length: replacement.length))
        replace(range, with: replacement, selection: selectedRange())
    }

    private func formatInline(_ command: Command, in storage: NSAttributedString, selection: NSRange) {
        if selection.length == 0 {
            let current = HostedFeedbackMarkup.style(in: typingAttributes)
            typingAttributes = HostedFeedbackMarkup.attributes(toggling(command, on: current, remove: has(command, current)))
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
            replacement.setAttributes(HostedFeedbackMarkup.attributes(style), range: range)
        }
        replace(selection, with: replacement, selection: selection)
    }

    private func formatCodeBlock(in storage: NSAttributedString, selection: NSRange) {
        if let (_, range) = codeAtSelection {
            let replacement = NSAttributedString(string: storage.attributedSubstring(from: range).string,
                attributes: HostedFeedbackMarkup.attributes(.plain))
            replace(range, with: replacement, selection: selection)
            return
        }
        guard !HostedFeedbackMarkup.containsCode(in: storage, range: selection) else { return }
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
            typingAttributes = HostedFeedbackMarkup.attributes(code)
        } else if typingAttributes[.hostedCode] != nil || mode == .markdown {
            typingAttributes = HostedFeedbackMarkup.attributes(.plain)
        }
    }

    private func has(_ command: Command, _ style: HostedFeedbackMarkdown.Style) -> Bool {
        switch command {
        case .bold: style == .bold || style == .boldItalic
        case .italic: style == .italic || style == .boldItalic
        case .inlineCode: style == .inlineCode
        case .codeBlock: false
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

private extension NSAttributedString.Key {
    static let hostedStyle = Self("Gitter.HostedFeedbackStyle")
    static let hostedCode = Self("Gitter.HostedFeedbackCode")
    static let hostedFenceEnd = Self("Gitter.HostedFeedbackFenceEnd")
}

@MainActor
private enum HostedFeedbackMarkup {
    typealias Block = HostedFeedbackMarkdown.Block
    typealias Span = HostedFeedbackMarkdown.Span
    typealias Style = HostedFeedbackMarkdown.Style

    static func attributed(_ blocks: [Block]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                let separator: String
                if case .codeBlock = blocks[index - 1] { separator = "\n" } else { separator = "\n\n" }
                text.append(NSAttributedString(string: separator, attributes: attributes(.plain)))
            }
            switch block {
            case .prose(let spans):
                for span in spans {
                    text.append(NSAttributedString(string: span.text, attributes: attributes(span.style)))
                }
            case .codeBlock(let content, let language):
                text.append(code(content, language: language))
            }
        }
        return text
    }

    // The last displayed newline gives empty blocks an insertion point. Its attribute
    // distinguishes it from newlines that belong to the actual code.
    static func code(_ text: String, language: String?) -> NSAttributedString {
        let attributes = attributes(HostedFeedbackCode(language: language))
        let result = NSMutableAttributedString(string: text, attributes: attributes)
        var boundary = attributes
        boundary[.hostedFenceEnd] = true
        result.append(NSAttributedString(string: "\n", attributes: boundary))
        return result
    }

    static func attributes(_ code: HostedFeedbackCode) -> [NSAttributedString.Key: Any] {
        attributes(.inlineCode).merging([.hostedCode: code]) { _, code in code }
    }

    static func attributes(_ style: Style) -> [NSAttributedString.Key: Any] {
        let size = NSFont.systemFontSize
        let base = NSFont.systemFont(ofSize: size)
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
        return result
    }

    static func style(in attributes: [NSAttributedString.Key: Any]) -> Style {
        style(of: attributes[.hostedStyle])
    }

    private static func style(of value: Any?) -> Style {
        switch value as? String {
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

    static func isPlain(_ text: NSAttributedString) -> Bool {
        var plain = true
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            if style(in: attributes) != .plain || attributes[.hostedCode] != nil {
                plain = false
                stop.pointee = true
            }
        }
        return plain
    }

    static func blocks(in text: NSAttributedString) -> [Block]? {
        var result: [Block] = []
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
                result.append(.codeBlock(text: raw.substring(with: content), language: code.language))
            } else {
                result.append(contentsOf: prose(in: text, range: range))
            }
        }
        return valid ? result : nil
    }

    private static func prose(in text: NSAttributedString, range: NSRange) -> [Block] {
        let raw = text.string as NSString
        var start = range.location
        var paragraphs: [Block] = []
        for paragraph in raw.substring(with: range).components(separatedBy: "\n\n") {
            let length = paragraph.utf16.count
            let leading = paragraph.utf16.prefix { $0 == 10 }.count
            let trailing = paragraph.utf16.reversed().prefix { $0 == 10 }.count
            if length > leading + trailing {
                var spans: [Span] = []
                let content = NSRange(location: start + leading, length: length - leading - trailing)
                text.enumerateAttribute(.hostedStyle, in: content) { value, range, _ in
                    spans.append(Span(text: raw.substring(with: range), style: style(of: value)))
                }
                paragraphs.append(.prose(spans))
            }
            start += length + 2
        }
        return paragraphs
    }
}

struct HostedFeedbackText: View {
    let source: String

    var body: some View {
        if let blocks = HostedFeedbackMarkdown.parse(source) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { item in
                    switch item.element {
                    case .prose(let spans):
                        Text(attributed(spans)).textSelection(.enabled)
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
        } else {
            Text(verbatim: source).textSelection(.enabled)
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
            paragraph.append(text)
        }
        return paragraph
    }
}
