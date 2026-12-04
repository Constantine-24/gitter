import GitCore
import SwiftUI

/// The detail pane. A commit, stash or comparison has its existing read-only inspector. The
/// Working Copy uses the wide lower workspace when History is above it; opening Find restores
/// the narrower stacked inspector beside the full-height list.
struct DetailView: View {
    @Environment(RepositoryStore.self) private var store
    @State private var lineSelection = DiffLineSelection()
    /// Makes the commit's file list claim keyboard focus when it is clicked, so its selection
    /// draws in the system highlight colour rather than the unemphasized grey. Defensive and
    /// undiagnosed, exactly as in `WorkingCopyFileList.isFocused` — see the reasoning there.
    @FocusState private var isFileListFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if store.keptChangesBarShown {
                KeptChangesBar()
                Divider()
            }
            if JournalSplitView.showsWideWorkingCopy(in: store) {
                workingCopyWorkspace
            } else {
                VSplitView {
                    top.background(SplitViewAutosave(name: "CommitDetail"))
                    diff
                }
            }
        }
        // Line ids are local to the displayed parse. A new file, side or changed payload
        // invalidates them; rearranging the inspector or rereading an equal diff doesn't.
        .onChange(of: DiffSource(store), initial: true) {
            lineSelection.clearAll()
            #if DEBUG
                DebugLaunchHooks.preselectLines(in: store.diff, selection: &lineSelection)
            #endif
        }
    }

    private struct DiffSource: Equatable {
        let selection: Selection
        let path: String?
        let isStaged: Bool
        let diffs: [FileDiff]

        @MainActor init(_ store: RepositoryStore) {
            selection = store.selection
            path = store.selectedPath
            isStaged = store.diffIsStaged
            diffs = store.diff
        }
    }

    private var diff: some View {
        DiffView(diffs: store.diff, hasSelection: store.selectedPath != nil, selection: $lineSelection)
            .frame(minHeight: 140)
    }

    private var workingCopyWorkspace: some View {
        VStack(spacing: 0) {
            Text(HistoryWording.workingCopy)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.bar)
            Divider()
            operationHeader
            GeometryReader { workspace in
                let controlsWidth = min(312, max(248, workspace.size.width * 0.26))
                HSplitView {
                    WorkingCopyControls(minimumListHeight: 76)
                        .frame(minWidth: 248, maxWidth: controlsWidth)
                    diff
                        .frame(minWidth: 300)
                }
            }
        }
    }

    @ViewBuilder
    private var operationHeader: some View {
        if let operation = store.operationInProgress {
            OperationBar(operation: operation)
        } else if let halted = store.haltedSequence {
            HaltedSequenceBar(halted: halted)
        }
    }

    @ViewBuilder
    private var top: some View {
        switch store.selection {
        case .workingCopy:
            VStack(spacing: 0) {
                operationHeader
                WorkingCopyControls(minimumListHeight: 120)
            }
            // In the narrow inspector, cap the file list and composer to keep the diff visible.
            .frame(minHeight: 280, maxHeight: 460)
        case .commit(let sha):
            VStack(alignment: .leading, spacing: 0) {
                if let line = HistoryWording.selectionLine(store.selectedCommits.count) {
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                }
                commitHeader(sha)
                Divider()
                commitFileList
            }
            .frame(minHeight: 140)
        case .stash(let sha):
            StashDetailView(sha: sha)
                .frame(minHeight: 140)
        case .comparisonChanges:
            VStack(alignment: .leading, spacing: 0) {
                if let comparison = store.comparison {
                    comparisonHeader(comparison)
                }
                Divider()
                commitFileList
            }
            // Taller than a commit's: the header has up to four lines, and the files must still
            // show a few rows under it.
            .frame(minHeight: 260)
        case .historyEnd:
            // The history's end row is never selected (`RepositoryStore.select` refuses it).
            EmptyView()
        }
    }

    // MARK: - The changes a comparison's B brings (B3)

    /// What the files below are: the changes B brings, from which merge base — or why there are
    /// none — and the two counts.
    private func comparisonHeader(_ c: Comparison) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(CompareWording.headerTitle(c))
                .font(.headline)
            Text(CompareWording.baseLine(c))
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(CompareWording.countsLine(c))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let line = CompareWording.filesLine(c, fileCount: store.comparisonFiles?.count) {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }

    // MARK: - Header

    @ViewBuilder
    private func commitHeader(_ sha: String) -> some View {
        if let commit = store.commitForDetail(sha) {
            commitHeader(commit)
        } else {
            Text(sha).font(.system(.body, design: .monospaced)).padding(8)
        }
    }

    private func commitHeader(_ commit: Commit) -> some View {
        let prefix = Text(verbatim: commit.shortSha).fontWeight(.semibold)
        let suffix = Text(verbatim: String(commit.sha.dropFirst(commit.shortSha.count))).foregroundStyle(.secondary)
        return VStack(alignment: .leading, spacing: 4) {
            Text(commit.summary)
                .font(.headline)
                .textSelection(.enabled)
            Text("\(commit.authorName) · \(commit.authorDate.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(prefix)\(suffix)")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
            if !commit.parents.isEmpty {
                Text("Parents: " + commit.parents.map { String($0.prefix(7)) }.joined(separator: ", "))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }

    // MARK: - File list

    private var commitFileList: some View {
        List(store.detailFiles, selection: pathBinding) { file in
            HStack(spacing: 6) {
                ChangeBadge(kind: file.staged)
                Text(file.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .tag(file.path)
        }
        .listStyle(.inset)
        .focused($isFileListFocused)
        .simultaneousGesture(TapGesture().onEnded { isFileListFocused = true })
        .overlay {
            if store.detailFiles.isEmpty {
                if store.selection == .comparisonChanges, let comparison = store.comparison {
                    ContentUnavailableView(
                        comparison.mergeBases.isEmpty ? CompareWording.noHistoryTitle : CompareWording.noChangesTitle,
                        systemImage: "arrow.left.arrow.right")
                } else {
                    ContentUnavailableView("No Files", systemImage: "doc")
                }
            }
        }
    }

    private var pathBinding: Binding<String?> {
        Binding(
            get: { store.selectedPath },
            set: { newValue in
                guard newValue != store.selectedPath else { return }
                store.selectPath(newValue)
            }
        )
    }
}

/// Keep the draft and its actions in reach when the outer divider gives the lower pane
/// less height than the file list and a long operation message need together.
private struct WorkingCopyControls: View {
    let minimumListHeight: CGFloat
    @State private var composerHeight: CGFloat?

    var body: some View {
        GeometryReader { pane in
            let listMinimum = min(minimumListHeight, pane.size.height / 2)
            let maximumComposerHeight = max(0, pane.size.height - listMinimum - 1)
            VStack(spacing: 0) {
                WorkingCopyFileList()
                    .frame(minHeight: listMinimum)
                    .layoutPriority(1)
                Divider()
                ScrollView(.vertical) {
                    CommitComposerView()
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { composerHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(composerHeight ?? maximumComposerHeight, maximumComposerHeight))
            }
        }
    }
}

/// A single-letter badge for a `ChangeKind`, as git's status letters.
struct ChangeBadge: View {
    let kind: ChangeKind?

    var body: some View {
        Text(letter)
            .font(.system(.caption, design: .monospaced).weight(.bold))
            .frame(width: 16, height: 16)
            .background(color.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(color)
    }

    private var letter: String {
        switch kind {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .typeChanged: "T"
        case .unmerged: "U"
        case .untracked: "?"
        case .ignored: "!"
        case .unknown, nil: "·"
        }
    }

    private var color: Color {
        switch kind {
        case .added, .untracked: .green
        case .deleted: .red
        case .modified, .typeChanged: .blue
        case .renamed, .copied: .purple
        case .unmerged: .orange
        case .ignored, .unknown, nil: .secondary
        }
    }
}
