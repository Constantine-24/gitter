import AppKit
import SwiftUI
import Testing

@testable import Gitter

@MainActor @Suite(.serialized, .leavesTheRealDefaultsAlone)
struct DiffControlsTests {
    @Test(.timeLimit(.minutes(1))) func accessibleLinePicksApplyOnlyThoseLinesWithFindOpen() async throws {
        let repo = try ScratchRepo()
        defer { repo.remove() }
        let base = "start\nretry = 5\nspacer\nlookup = old\nend\n"
        let changed = "start\nretry = 6\nspacer\nlookup = new\nend\n"
        try repo.commit("policy.txt", base, "routing policy")
        try repo.write("policy.txt", changed)
        let (store, cleanup) = await openedTestStore(repo)
        defer { cleanup() }
        store.select("policy.txt", staged: false)
        await waitUntilIdle(store)
        store.openSearch()
        store.setSearchQuery("routing")
        try #require(await waitUntil("the Find query to finish") { store.commitSearch?.status == .done })

        let host = NSHostingView(rootView: DetailView().environment(store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        func element(_ title: String, in node: AnyObject) -> AnyObject? {
            if node.accessibilityLabel?() == title || node.accessibilityTitle?() == title { return node }
            return node.accessibilityChildren?()?.lazy.compactMap { element(title, in: $0 as AnyObject) }.first
        }
        func control(_ title: String) -> AnyObject? {
            host.layoutSubtreeIfNeeded()
            return element(title, in: host)
        }

        try #require(await waitUntil("the hunk action to mount in the narrow diff") { control("Stage Hunk") != nil })
        let removed = try #require(control("Removed line 2: retry = 5"))
        let added = try #require(control("Added line 2: retry = 6"))
        #expect(removed.accessibilityRole?() == .checkBox)
        #expect(added.accessibilityRole?() == .checkBox)
        try #require(removed.accessibilityPerformPress?() == true)
        try #require(added.accessibilityPerformPress?() == true)
        try #require(await waitUntil("both accessible line actions to update the Stage count") {
            control("Stage 2 Lines") != nil
        })

        let stage = try #require(control("Stage 2 Lines"))
        let frame = try #require(stage.accessibilityFrame?())
        let natural = NSHostingView(rootView: Button("Stage 2 Lines") {}.controlSize(.small)).fittingSize.width
        #expect(frame.width >= natural - 1)
        try #require(stage.accessibilityPerformPress?() == true)
        await waitUntilIdle(store)
        #expect(store.commitSearch?.query == "routing")
        #expect(try repo.git("show", ":policy.txt") == "start\nretry = 6\nspacer\nlookup = old\nend\n")
        #expect(try Data(contentsOf: repo.url.appendingPathComponent("policy.txt")) == Data(changed.utf8))
    }
}
