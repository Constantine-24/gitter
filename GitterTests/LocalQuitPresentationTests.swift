import AppKit
import Testing

@testable import Gitter

@MainActor @Suite(.leavesTheRealDefaultsAlone) struct LocalQuitPresentationTests {
    private func controls<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return [view as? T].compactMap { $0 } + view.subviews.flatMap { controls(type, in: $0) }
    }

    @Test func pendingControlsOnlyOfferCancelQuit() throws {
        let panel = LocalQuitPanel()
        defer { panel.dismiss() }
        var choices: [LocalQuitChoice] = []
        panel.present(.init(phase: .waiting, rows: [])) { choices.append($0) }
        let buttons = controls(NSButton.self, in: panel.contentView)
        #expect(buttons.map(\.title) == ["Cancel Quit"])
        #expect(panel.title == "Finishing Git operations")
        try #require(buttons.first).performClick(nil)
        panel.performClose(nil)
        #expect(choices == [.cancelQuit, .cancelQuit])
    }

    @Test func keepOpenIsTheDefaultAfterSuccess() throws {
        let panel = LocalQuitPanel()
        defer { panel.dismiss() }
        var choices: [LocalQuitChoice] = []
        panel.present(.init(phase: .clean, rows: [])) { choices.append($0) }
        let buttons = controls(NSButton.self, in: panel.contentView)
        #expect(panel.defaultButtonCell?.title == "Keep Open")
        #expect(buttons.first { $0.title == "Quit Gitter" }?.keyEquivalent == "")
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53))
        #expect(panel.performKeyEquivalent(with: enter))
        #expect(panel.performKeyEquivalent(with: escape))
        panel.performClose(nil)
        #expect(choices == [.keepOpen, .keepOpen, .keepOpen])
        try #require(buttons.first { $0.title == "Quit Gitter" }).performClick(nil)
        #expect(choices.last == .quitGitter)
    }

    @Test func attentionOffersTheAffectedRepositories() {
        let owners = [NSObject(), NSObject(), NSObject()]
        let paths = ["/a/repo", "/b/repo", "/c/repo"]
        let rows = owners.enumerated().map { index, owner in
            LocalQuitPresentation.Row(store: ObjectIdentifier(owner), mutation: nil, repository: "repo",
                path: paths[index], detail: index == 0 ? "Commit finished" : "Resolve the conflicts",
                status: index == 0 ? .completed : .attention)
        }
        let panel = LocalQuitPanel()
        defer { panel.dismiss() }
        var choices: [LocalQuitChoice] = []
        panel.present(.init(phase: .attention, rows: rows)) { choices.append($0) }
        let buttons = controls(NSButton.self, in: panel.contentView)
        let text = controls(NSTextField.self, in: panel.contentView).map(\.stringValue)
        #expect(paths.allSatisfy { text.contains($0) })
        #expect(text.contains("Commit finished"))
        #expect(text.contains("Resolve the conflicts"))
        #expect(!buttons.contains { $0.title == "Quit Gitter" })
        for button in buttons where button.title == "Show Repository" { button.performClick(nil) }
        #expect(choices == owners.dropFirst().map { .showRepository(ObjectIdentifier($0)) })
    }
}
