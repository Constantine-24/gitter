import AppKit
import SwiftUI

/// A split whose direction can change without reparenting either pane. Putting the same SwiftUI
/// table in separate HSplitView and VSplitView branches would give it a new native scroll view.
struct JournalSplitView: NSViewRepresentable {
    @Environment(RepositoryStore.self) private var store
    @Environment(\.findCommitsFocusRequest) private var findCommitsFocusRequest
    @Environment(\.isEnabled) private var isEnabled

    var wideWorkingCopy: Bool
    let historyFocusRequest: UUID?

    /// Find and Compare need the full-height list, including while Find's query is blank.
    static func showsWideWorkingCopy(in store: RepositoryStore) -> Bool {
        store.selection == .workingCopy && store.commitSearch == nil && store.comparison == nil
    }

    func makeNSView(context: Context) -> NativeSplit {
        NativeSplit(
            history: history, detail: detail, wideWorkingCopy: wideWorkingCopy,
            store: store, focusRequest: findCommitsFocusRequest,
            historyFocusRequest: historyFocusRequest, enabled: isEnabled)
    }

    func updateNSView(_ split: NativeSplit, context: Context) {
        let changedStore = split.store !== store
        let changedEnabled = split.enabled != isEnabled
        if changedStore || changedEnabled || split.focusRequest != findCommitsFocusRequest {
            split.history.rootView = history
            split.focusRequest = findCommitsFocusRequest
        }
        let sameRepository = split.updateRoot(store.root)
        if split.isVertical == wideWorkingCopy {
            split.reorient(wideWorkingCopy: wideWorkingCopy, preserveScroll: sameRepository && !changedStore)
        }
        if changedStore || changedEnabled {
            split.detail.rootView = detail
        }
        split.store = store
        split.enabled = isEnabled
        split.updateHistoryFocus(historyFocusRequest)
    }

    // Only the two values consumed below this hosting boundary need bridging. The nested
    // hosts derive their appearance and window responders from the same AppKit window.
    private var history: AnyView {
        AnyView(CommitListView().environment(store)
            .environment(\.findCommitsFocusRequest, findCommitsFocusRequest)
            .disabled(!isEnabled))
    }

    private var detail: AnyView {
        AnyView(DetailView().environment(store).disabled(!isEnabled))
    }

    final class NativeSplit: NSSplitView {
        let history: NSHostingView<AnyView>
        let detail: NSHostingView<AnyView>
        var store: RepositoryStore
        var focusRequest: Int
        var enabled: Bool

        private var historyFocusRequest: UUID?
        private var repositoryRoot: URL?
        private var journalFraction: CGFloat?
        private var journalHorizontalOffset: CGFloat?
        private var workingCopyFraction: CGFloat?
        private var needsDividerPosition = true
        private let dividerDelegate = DividerDelegate()

        init(
            history: AnyView, detail: AnyView, wideWorkingCopy: Bool,
            store: RepositoryStore, focusRequest: Int, historyFocusRequest: UUID?, enabled: Bool
        ) {
            self.history = NSHostingView(rootView: history)
            self.detail = NSHostingView(rootView: detail)
            self.store = store
            repositoryRoot = store.root
            self.focusRequest = focusRequest
            self.historyFocusRequest = historyFocusRequest
            self.enabled = enabled
            super.init(frame: .zero)
            dividerStyle = .thin
            isVertical = !wideWorkingCopy
            // AppKit consults the split delegate from respondsToSelector during keyboard
            // menu validation. Keep the delegate separate to avoid recursive forwarding.
            delegate = dividerDelegate
            // AppKit sets the pane frames. A nested SwiftUI host must not impose its intrinsic
            // size on the split, especially when the layout rotates at the minimum window width.
            self.history.sizingOptions = []
            self.detail.sizingOptions = []
            addArrangedSubview(self.history)
            addArrangedSubview(self.detail)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func updateHistoryFocus(_ request: UUID?) {
            guard historyFocusRequest != request else { return }
            historyFocusRequest = request
            guard let request else { return }
            let store = store
            // Let SwiftUI remove Find's field editor and uncover History before focusing the table.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.store === store, store.historyFocusRequest == request,
                      self.enabled, !store.isClosed, !store.isTerminating,
                      store.commitSearch == nil, !store.historyIsCovered, store.searchBlockedReason == nil,
                      store.workingCopyReview == nil, store.hostedReview == nil,
                      let window = self.window, window.isKeyWindow, window.attachedSheet == nil,
                      let table = Self.historyTable(in: self.history), table.acceptsFirstResponder,
                      !table.isHiddenOrHasHiddenAncestor else { return }
                window.makeFirstResponder(table)
            }
        }

        /// The sidebar can reuse one store and window to open another worktree. Its Journal
        /// starts with no horizontal offset saved by the previous repository's browsing pane.
        func updateRoot(_ root: URL?) -> Bool {
            guard repositoryRoot != root else { return true }
            repositoryRoot = root
            journalHorizontalOffset = nil
            return false
        }

        func reorient(wideWorkingCopy: Bool, preserveScroll: Bool) {
            let scroll = preserveScroll ? Self.historyTable(in: history)?.enclosingScrollView : nil
            let origin = scroll?.contentView.bounds.origin
            if isVertical {
                journalHorizontalOffset = origin?.x
            }
            let available = length(bounds.size) - dividerThickness
            if available > 0 {
                let fraction = length(history.frame.size) / available
                if isVertical {
                    journalFraction = fraction
                } else {
                    workingCopyFraction = fraction
                }
            }

            // AppKit keeps independent saved positions for the two divider directions.
            // Stop saving the old frames before changing their coordinate system.
            autosaveName = nil
            isVertical = !wideWorkingCopy
            needsDividerPosition = true
            adjustSubviews()
            positionDividerIfNeeded()
            history.layoutSubtreeIfNeeded()

            // Both layouts follow the same vertical anchor. The wider table can clamp its
            // horizontal offset, so restore the browsing pane's position when returning to it.
            if let scroll, let origin {
                let clip = scroll.contentView
                var target = clip.bounds
                target.origin.y = origin.y
                if isVertical, let journalHorizontalOffset {
                    target.origin.x = journalHorizontalOffset
                }
                clip.scroll(to: clip.constrainBoundsRect(target).origin)
                scroll.reflectScrolledClipView(clip)
            }
        }

        override func layout() {
            super.layout()
            positionDividerIfNeeded()
        }

        private func positionDividerIfNeeded() {
            let available = length(bounds.size) - dividerThickness
            guard needsDividerPosition, available > 0 else { return }
            needsDividerPosition = false
            let name = isVertical ? "CommitListDetail" : "WorkingCopyJournalDetail"
            let savedName = SplitViewAutosave.autosaveName(name, isRunningTests: TestHost.isRunningTests)
            let remembered = isVertical ? journalFraction : workingCopyFraction
            // Set a first-use default before attaching the AppKit autosave name, which can
            // restore a newer position from an earlier window. Within this window, its own
            // divider position takes precedence when moving between the layouts.
            if remembered == nil {
                setPosition(available * (isVertical ? 0.5 : 0.32), ofDividerAt: 0)
            }
            autosaveName = savedName
            if let remembered {
                setPosition(available * remembered, ofDividerAt: 0)
            }
        }

        private func length(_ size: NSSize) -> CGFloat {
            isVertical ? size.width : size.height
        }

        private var dividerRange: ClosedRange<CGFloat> {
            let available = max(0, length(bounds.size) - dividerThickness)
            let historyMinimum: CGFloat = isVertical ? 360 : 116
            let detailMinimum: CGFloat = isVertical ? 320 : 300
            let scale = min(1, available / (historyMinimum + detailMinimum))
            let lower = historyMinimum * scale
            return lower...max(lower, available - detailMinimum * scale)
        }

        private func resizePanes(from oldSize: NSSize) {
            let available = max(0, length(bounds.size) - dividerThickness)
            let range = dividerRange
            let previous = length(oldSize) - dividerThickness
            let fraction = previous > 0 ? length(history.frame.size) / previous : 0.5
            let position = min(range.upperBound, max(range.lowerBound, available * fraction))
            if isVertical {
                history.frame = NSRect(x: 0, y: 0, width: position, height: bounds.height)
                detail.frame = NSRect(x: position + dividerThickness, y: 0,
                                      width: available - position, height: bounds.height)
            } else {
                history.frame = NSRect(x: 0, y: 0, width: bounds.width, height: position)
                detail.frame = NSRect(x: 0, y: position + dividerThickness,
                                      width: bounds.width, height: available - position)
            }
        }

        private final class DividerDelegate: NSObject, NSSplitViewDelegate {
            func splitView(
                _ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int
            ) -> CGFloat {
                guard let split = splitView as? NativeSplit else { return proposed }
                return max(proposed, split.dividerRange.lowerBound)
            }

            func splitView(
                _ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int
            ) -> CGFloat {
                guard let split = splitView as? NativeSplit else { return proposed }
                return min(proposed, split.dividerRange.upperBound)
            }

            func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
                (splitView as? NativeSplit)?.resizePanes(from: oldSize)
            }
        }

        private static func historyTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.numberOfColumns == 5 { return table }
            return view.subviews.lazy.compactMap { historyTable(in: $0) }.first
        }
    }
}
