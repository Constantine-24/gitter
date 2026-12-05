import AppKit
import SwiftUI
import Testing

@testable import Gitter

@MainActor @Suite(.leavesTheRealDefaultsAlone)
struct WorkingCopyHeaderTests {
    @Test(.timeLimit(.minutes(1))) func wrappedActionsStayInsideTheirNativeListRows() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        try repo.commit("tracked.txt", "original\n", "base")
        try repo.write("untracked.txt", "new\n")
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        try #require(store.stagedFiles.isEmpty && store.unstagedFiles.count == 1)

        let host = NSHostingView(rootView: WorkingCopyFileList().environment(store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 248, height: 440),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        try #require(await waitUntil("the working copy list to mount") {
            host.layoutSubtreeIfNeeded()
            return (Self.table(in: host)?.numberOfRows ?? 0) >= 4
        })
        let table = try #require(Self.table(in: host))

        for (primary, secondary) in [
            ("Unstage All", WorkingCopyReviewWording.reviewChanges),
            ("Stage All", DiscardWording.discardAll),
        ] {
            let row = try #require((0..<table.numberOfRows).first { index in
                guard let row = table.rowView(atRow: index, makeIfNecessary: false) else { return false }
                return Self.buttonFrame(primary, in: row) != nil
            })
            let view = try #require(table.rowView(atRow: row, makeIfNecessary: false))
            let first = try #require(Self.buttonFrame(primary, in: view))
            let second = try #require(Self.buttonFrame(secondary, in: view))
            let frame = window.convertToScreen(table.convert(table.rect(ofRow: row), to: nil))
            #expect(first.minY > second.midY, "the secondary action must wrap below the primary")
            #expect(frame.insetBy(dx: 0, dy: 1).contains(second),
                    "the wrapped action must fit above the native row separator (row \(frame), action \(second))")
        }
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap(table(in:)).first
    }

    private static func buttonFrame(_ title: String, in node: AnyObject) -> NSRect? {
        if node.accessibilityRole?() == .button,
            node.accessibilityLabel?() == title || node.accessibilityTitle?() == title {
            return node.accessibilityFrame?()
        }
        return (node.accessibilityChildren?() ?? []).lazy.compactMap {
            buttonFrame(title, in: $0 as AnyObject)
        }.first
    }
}
