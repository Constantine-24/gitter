import AppKit
import GitCore
import GitterSyntax
import SwiftUI

struct DiffLineCommentAction {
    let title: String
    let perform: () -> Void
}

private enum DiffSelectionWording {
    static func linesAction(_ count: Int, staged: Bool) -> String {
        let verb = staged ? "Unstage" : "Stage"
        return "\(verb) \(count) \(count == 1 ? "Line" : "Lines")"
    }

    static func changedLine(_ line: DiffLine) -> String {
        if let number = line.newNumber {
            return "Added line \(number): \(line.displayText)"
        }
        if let number = line.oldNumber {
            return "Removed line \(number): \(line.displayText)"
        }
        return line.displayText
    }
}

/// One hunk: the `@@` header with its stage/unstage buttons, then the hunk's lines.
///
/// Deliberately *not* wrapped in a stack of its own — the header and the `ForEach` over the
/// lines go straight into the enclosing `LazyVStack`, so a long hunk's rows are still built as
/// they scroll into view.
struct DiffHunkView: View {
    let file: FileDiff
    let hunk: Hunk
    /// Whether this file's diff can be staged piece by piece. False for commit diffs, for
    /// untracked, binary and renamed files: then the hunk renders as the read-only diff it was
    /// before — no buttons, no gutter clicks, no hover.
    let canStage: Bool
    let canCopy: Bool
    /// The file's syntax colours by line (`RepositoryStore.diffSyntax`), nil until they are read.
    let tokens: [DiffLine.ID: [SyntaxToken]]?
    @Binding var selection: DiffLineSelection
    var lineComments: ((DiffLine) -> [DiffLineCommentAction])? = nil
    var hostedFeedback: ((DiffLine) -> HostedReviewLineFeedback?)? = nil
    var hostedRowFocus: ((DiffLine) -> HostedReviewDiffRowFocus?)? = nil

    @Environment(RepositoryStore.self) private var store

    static let numberWidth: CGFloat = 44

    var body: some View {
        // Read once per hunk rather than once per line: `ids(for:)` is a dictionary lookup.
        let ids = canStage ? selection.ids(for: hunk) : []

        header(selectedCount: ids.count)

        // Identified by the whole line, not by `DiffLine.id`. That id is a running index
        // within one parse, so after a reload index 7 usually names a *different* line —
        // and the lazy stack, seeing an id it already has, keeps the row it drew before and
        // never asks it to redraw. (Reproduced on the pre-Task-8 code too: staging anything
        // left the rows below it showing the previous diff's text and numbers.) Hashing the
        // text of each line costs one pass per reload and nothing while scrolling.
        ForEach(hunk.lines, id: \.self) { line in
            let feedback = hostedFeedback?(line)
            let focus = hostedRowFocus?(line)
            let row = DiffLineRow(
                line: line,
                tokens: tokens?[line.id],
                isSelected: ids.contains(line.id),
                isSelectable: canStage && (line.kind == .added || line.kind == .removed),
                comments: lineComments?(line) ?? [],
                hostedFeedback: feedback,
                hostedFocus: focus
            ) { extending in
                if extending {
                    selection.extend(to: line, in: hunk)
                } else {
                    selection.toggle(line, in: hunk)
                }
            }
            if let focus {
                VStack(alignment: .leading, spacing: 0) {
                    row.onScrollVisibilityChange(threshold: 0.01, focus.setVisible)
                        .onDisappear { focus.setVisible(false) }
                    if let feedback, feedback.isExpanded { feedback.cards(focus: focus) }
                }
                .id(line.id)
            } else {
                row
            }
        }
    }

    // MARK: - Header

    /// The range shares a row with the actions when there is room. At a narrow width, the
    /// actions have their own row so the full Stage or Unstage title stays visible.
    private func header(selectedCount: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                rangeTitle
                if canCopy || canStage { Spacer(minLength: 12) }
                copyButton
                if canStage { buttons(selectedCount: selectedCount) }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    rangeTitle
                    Spacer(minLength: 8)
                    copyButton
                }
                if canStage {
                    buttons(selectedCount: selectedCount)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .headerRow(background: .quinary)
    }

    private var rangeTitle: some View {
        Text(hunk.header)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    @ViewBuilder private var copyButton: some View {
        if canCopy {
            Button {
                store.copyDiff(file, hunkID: hunk.id)
            } label: {
                Label(ClipboardPatchWording.copyHunk, systemImage: "doc.on.doc")
                    .labelStyle(.iconOnly)
            }
            .accessibilityLabel(ClipboardPatchWording.copyHunk)
            .help(ClipboardPatchWording.copyHunk)
        }
    }

    private func buttons(selectedCount: Int) -> some View {
        HStack(spacing: 6) {
            if selectedCount == 0 {
                let blocked = store.operationBlocksApplying(
                    file, hunkIDs: [hunk.id], lineIDs: nil)
                // `diffIsStaged`, not `stagedView`: the label has to describe the diff these
                // buttons act on, which for a moment after a side change is still the old one.
                Button(store.diffIsStaged ? "Unstage Hunk" : "Stage Hunk") {
                    store.applyHunk(hunk, in: file)
                }
                // Mutations are serialized in the store; the disabled state is what says so.
                // `blocked` is the other reason: this selection covers a whole added file, so
                // it would run `git restore --staged` rather than a patch — see
                // `operationBlocksApplying`.
                .fixedSize(horizontal: true, vertical: false)
                .disabled(
                    store.isMutating || blocked,
                    help: blocked ? store.operationInProgress?.unstagingBlockedHelp : nil)
                discardButton(lines: nil)
            } else {
                let ids = selection.ids(for: hunk)
                let blocked = store.operationBlocksApplying(file, hunkIDs: [hunk.id], lineIDs: ids)
                Button(DiffSelectionWording.linesAction(selectedCount, staged: store.diffIsStaged)) {
                    store.applyLines(ids, of: hunk, in: file)
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(
                    store.isMutating || blocked,
                    help: blocked ? store.operationInProgress?.unstagingBlockedHelp : nil)
                discardButton(lines: ids)
                // Clearing writes nothing to git, so a mutation in flight is no reason to
                // refuse it — dropping a selection is exactly what a user does while waiting.
                Button("Clear") { selection.clear(hunk) }
                    .buttonStyle(.borderless)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    /// "Discard Hunk…", "Discard N Lines…" or — when the file cannot be discarded line-wise, or
    /// the patch would have a context-free hunk — "Discard File…" (`HunkDiscardOffer`). On the
    /// unstaged side only: the staged side's discard is the row's, which takes both layers.
    @ViewBuilder
    private func discardButton(lines: Set<DiffLine.ID>?) -> some View {
        if let offer = HunkDiscardOffer.offer(
            for: file, hunk: hunk.id, lines: lines, onUnstagedSide: !store.diffIsStaged)
        {
            let reason = store.discardBlockedReason(forDiffOf: file)
            Button(offer.title) { store.requestDiscardHunk(hunk.id, lines: lines, in: file) }
                .disabled(reason != nil, help: reason)
        }
    }
}

/// One diff line: a clickable gutter (numbers, selection bar, +/- marker) and the text.
private struct DiffLineRow: View {
    let line: DiffLine
    /// The line's syntax colours, ranges in UTF-16 units of `displayText`; nil draws it plain.
    let tokens: [SyntaxToken]?
    let isSelected: Bool
    let isSelectable: Bool
    let comments: [DiffLineCommentAction]
    let hostedFeedback: HostedReviewLineFeedback?
    let hostedFocus: HostedReviewDiffRowFocus?
    /// Called with `true` for a shift-click, which extends the range instead of toggling.
    let onTap: (Bool) -> Void

    @State private var isHovering = false
    @FocusState private var isGutterFocused: Bool

    var body: some View {
        // Top-aligned so a line that wraps to several visual rows still keeps its line numbers
        // and +/- marker level with the *first* one, not centred across the whole wrapped height.
        HStack(alignment: .top, spacing: 0) {
            gutter
            // Its own equatable view, so a hover or a selection in the hunk, which re-evaluates
            // this row, doesn't build the coloured text again: only a new line or new tokens do.
            DiffLineText(line: line, tokens: tokens)
                .equatable()
                // Stays selectable: the click gesture is on the gutter only, so dragging over
                // the text still selects it for copying.
                .textSelection(.enabled)
                // Wraps to the row's width and grows vertically instead of running past the
                // pane's edge and getting clipped there — the pane no longer scrolls sideways.
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 6)
                .padding(.trailing, 12)
            if let hostedFeedback { hostedFeedback.marker.hostedDiffFocus(.feedback, in: hostedFocus) }
            ForEach(comments, id: \.title) { comment in
                Button(action: comment.perform) {
                    Label(comment.title, systemImage: "plus.bubble")
                        .labelStyle(.iconOnly)
                        .font(.caption)
                        .frame(width: 22)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(comment.title)
                .hostedDiffFocus(.comment, in: hostedFocus)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
    }

    /// The gutter owns line selection. The adjacent code text stays available for text selection.
    @ViewBuilder
    private var gutter: some View {
        // Top-aligned so the numbers and marker — each one line tall — sit on the wrapped
        // text's first visual line rather than centring against the selection bar, which
        // (being a plain flexible Rectangle) stretches to the row's full wrapped height.
        let content = HStack(alignment: .top, spacing: 0) {
            number(line.oldNumber)
            number(line.newNumber)
            Rectangle()
                .fill(isSelected ? Color.accentColor : Color.clear)
                .frame(width: 3)
                .padding(.leading, 4)
            Text(marker)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 10)
        }
        .frame(maxHeight: .infinity)

        if isSelectable {
            content
                .background(isHovering ? Color.accentColor.opacity(0.18) : Color.clear)
                .contentShape(.rect)
                .onTapGesture {
                    isGutterFocused = true
                    onTap(NSEvent.modifierFlags.contains(.shift))
                }
                .focusable()
                .focused($isGutterFocused)
                .focusEffectDisabled()
                .overlay {
                    if isGutterFocused {
                        Rectangle().strokeBorder(Color.accentColor, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .onKeyPress(.space, phases: .down) { press in
                    onTap(press.modifiers.contains(.shift))
                    return .handled
                }
                .accessibilityRepresentation {
                    Toggle(DiffSelectionWording.changedLine(line), isOn: Binding(
                        get: { isSelected },
                        set: { if $0 != isSelected { onTap(false) } }
                    ))
                    .toggleStyle(.checkbox)
                }
                #if DEBUG
                    .harnessButton("Toggle diff line \(line.id)") { onTap(false) }
                #endif
                .onHover { isHovering = $0 }
        } else {
            content
        }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .font(.system(.caption, design: .monospaced).monospacedDigit())
            .foregroundStyle(.tertiary)
            .frame(width: DiffHunkView.numberWidth, alignment: .trailing)
            .padding(.trailing, 4)
    }

    private var marker: String {
        switch line.kind {
        case .added: "+"
        case .removed: "-"
        case .context: " "
        case .noNewline: "\\"
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: Color.green.opacity(isSelected ? 0.30 : 0.15)
        case .removed: Color.red.opacity(isSelected ? 0.30 : 0.15)
        case .context, .noNewline: Color.clear
        }
    }
}

/// A diff line's text, plain or with its syntax colours: the part of `DiffLineRow` that depends
/// only on the line and its tokens, compared by them, so SwiftUI builds it again only when they
/// change (`.equatable()`).
private struct DiffLineText: View, Equatable {
    let line: DiffLine
    /// Ranges in UTF-16 units of `displayText`; nil draws it plain.
    let tokens: [SyntaxToken]?

    nonisolated static func == (a: Self, b: Self) -> Bool { a.line == b.line && a.tokens == b.tokens }

    var body: some View {
        text
            .font(.system(.body, design: .monospaced))
            .italic(line.kind == .noNewline)
            .foregroundStyle(
                line.kind == .noNewline ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
            )
    }

    /// The line's text: plain, or with a foreground colour on each token's characters. Every
    /// modifier after it in `body` is the same either way, so only the code's colour changes.
    private var text: Text {
        let display = line.displayText
        guard let tokens, !tokens.isEmpty, line.kind != .noNewline, !display.isEmpty else {
            return Text(display.isEmpty ? " " : display)
        }
        var attributed = AttributedString(display)
        let length = display.utf16.count
        for token in tokens where token.range.upperBound <= length {
            let lower = String.Index(utf16Offset: token.range.lowerBound, in: display)
            let upper = String.Index(utf16Offset: token.range.upperBound, in: display)
            guard let start = AttributedString.Index(lower, within: attributed),
                let end = AttributedString.Index(upper, within: attributed), start < end
            else { continue }
            attributed[start..<end].foregroundColor = SyntaxColor.color(token.kind)
        }
        return Text(attributed)
    }
}
