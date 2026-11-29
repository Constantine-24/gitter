import AppKit

@MainActor final class LocalQuitPanel: NSPanel, NSWindowDelegate {
    static let shared = LocalQuitPanel()
    private var choose: ((LocalQuitChoice) -> Void)?
    private var phase: LocalQuitPresentation.Phase?
    private weak var previousWindow: NSWindow?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 470, height: 220),
                   styleMask: [.titled, .closable], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        titleVisibility = .hidden
        delegate = self
    }

    override var canBecomeKey: Bool { true }

    func present(_ state: LocalQuitPresentation, choose: @escaping (LocalQuitChoice) -> Void) {
        let wasVisible = isVisible
        let previousPhase = phase
        self.choose = choose
        phase = state.phase
        level = state.phase == .attention ? .normal : .floating
        if !wasVisible { previousWindow = NSApp.keyWindow }
        let explanation: String
        switch state.phase {
        case .waiting: (title, explanation) = (LocalQuitWording.waitingTitle, LocalQuitWording.waitingDetail)
        case .clean: (title, explanation) = (LocalQuitWording.cleanTitle, LocalQuitWording.cleanDetail)
        case .attention: (title, explanation) = (LocalQuitWording.attentionTitle, LocalQuitWording.attentionDetail)
        }

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 19, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString: explanation)
        subtitle.textColor = .secondaryLabelColor
        let footer = NSStackView()
        let safe = button(state.phase == .waiting ? LocalQuitWording.cancel : LocalQuitWording.keepOpen,
                          state.phase == .waiting ? .cancelQuit : .keepOpen)
        let affected = state.rows.filter { $0.status == .attention }
        let owners = Set(affected.map(\.store))
        if state.phase == .clean { footer.addArrangedSubview(button(LocalQuitWording.quit, .quitGitter)) }
        footer.addArrangedSubview(safe)
        if state.phase == .attention, owners.count == 1, let first = affected.first {
            footer.addArrangedSubview(button(LocalQuitWording.show, .showRepository(first.store)))
        }
        let width: CGFloat = 470
        let inset: CGFloat = 20
        let list = rows(state, multipleDestinations: owners.count > 1, width: width - 2 * inset)
        let layout = NSStackView(views: [heading, subtitle, list, footer])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 8
        layout.setCustomSpacing(16, after: subtitle)
        layout.setCustomSpacing(16, after: list)
        layout.edgeInsets = NSEdgeInsets(top: 4, left: inset, bottom: 18, right: inset)
        subtitle.widthAnchor.constraint(equalToConstant: width - 2 * inset).isActive = true
        let footerLine = NSView()
        footer.insertArrangedSubview(footerLine, at: 0)
        footerLine.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.widthAnchor.constraint(equalToConstant: width - 2 * inset).isActive = true
        let size = NSSize(width: width, height: layout.fittingSize.height)
        layout.frame.size = size
        contentView = layout
        setContentSize(size)
        safe.keyEquivalent = "\r"
        defaultButtonCell = safe.cell as? NSButtonCell
        initialFirstResponder = safe
        if !wasVisible {
            center()
            makeKeyAndOrderFront(nil)
        }
        if previousPhase != state.phase {
            makeFirstResponder(safe)
            if state.phase != .waiting {
                NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                    userInfo: [.announcement: "\(title). \(explanation)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    private func rows(_ state: LocalQuitPresentation, multipleDestinations: Bool, width: CGFloat) -> NSScrollView {
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 12
        list.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        let grouped = Dictionary(grouping: state.rows, by: \.repository)
        var destinations = Set<ObjectIdentifier>()
        for row in state.rows {
            let name = NSTextField(labelWithString: row.repository)
            name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            let labels = NSStackView(views: [name])
            labels.orientation = .vertical
            labels.spacing = 3
            labels.alignment = .leading
            if let path = row.path, Set(grouped[row.repository, default: []].map(\.store)).count > 1 {
                let directory = NSTextField(wrappingLabelWithString: path)
                directory.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                directory.textColor = .secondaryLabelColor
                labels.addArrangedSubview(directory)
            }
            let detail = NSTextField(wrappingLabelWithString: row.detail)
            detail.textColor = .secondaryLabelColor
            labels.addArrangedSubview(detail)
            let marker: NSView
            switch row.status {
            case .running:
                let spinner = NSProgressIndicator()
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.startAnimation(nil)
                marker = spinner
            case .completed, .attention:
                let symbol = row.status == .completed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
                image.contentTintColor = row.status == .completed ? .systemGreen : .systemOrange
                marker = image
            }
            if state.phase == .attention, multipleDestinations, row.status == .attention,
               destinations.insert(row.store).inserted {
                let show = button(LocalQuitWording.show, .showRepository(row.store))
                show.setAccessibilityHelp(row.path ?? row.repository)
                labels.addArrangedSubview(show)
            }
            let line = NSStackView(views: [marker, labels])
            line.alignment = .top
            line.spacing = 10
            marker.widthAnchor.constraint(equalToConstant: 16).isActive = true
            labels.widthAnchor.constraint(equalToConstant: width - 66).isActive = true
            detail.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
            list.addArrangedSubview(line)
        }
        let height = list.fittingSize.height
        list.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let scroll = NSScrollView()
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 9
        scroll.backgroundColor = .controlBackgroundColor
        scroll.hasVerticalScroller = height > 300
        scroll.documentView = list
        scroll.widthAnchor.constraint(equalToConstant: width).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: min(height, 300)).isActive = true
        if height > 300 { scroll.contentView.scroll(to: NSPoint(x: 0, y: list.isFlipped ? 0 : height - 300)) }
        return scroll
    }

    private final class ChoiceButton: NSButton {
        var select: (() -> Void)?
    }

    private func button(_ title: String, _ choice: LocalQuitChoice) -> NSButton {
        let button = ChoiceButton(title: title, target: self, action: #selector(clicked(_:)))
        button.select = { [choose] in choose?(choice) }
        return button
    }

    @objc private func clicked(_ sender: ChoiceButton) { sender.select?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            cancelOperation(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { choose?(phase == .waiting ? .cancelQuit : .keepOpen) }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancelOperation(nil)
        return false
    }

    func dismiss() {
        let restore = isKeyWindow
        orderOut(nil)
        if restore, let previousWindow, previousWindow.isVisible { previousWindow.makeKeyAndOrderFront(nil) }
        previousWindow = nil
        choose = nil
        phase = nil
    }
}
