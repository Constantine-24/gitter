import GitCore
import SwiftUI

/// Right-hand pane. For the working copy: the staged/unstaged file list and the commit box
/// above, the diff of the selected file below. For a commit, a stash entry or a comparison's
/// changes (B3): its header and file list above, the diff below (read-only).
struct DetailView: View {
    @Environment(RepositoryStore.self) private var store
    /// Makes the commit's file list claim keyboard focus when it is clicked, so its selection
    /// draws in the system highlight colour rather than the unemphasized grey. Defensive and
    /// undiagnosed, exactly as in `WorkingCopyFileList.isFocused` — see the reasoning there.
    @FocusState private var isFileListFocused: Bool

    var body: some View {
        // One split view for both selections: switching to a commit and back replaces its
        // top half, not the split itself, so the divider stays where the user put it.
        VStack(spacing: 0) {
            if store.keptChangesBarShown {
                KeptChangesBar()
                Divider()
            }
            VSplitView {
                top
                DiffView(diffs: store.diff, hasSelection: store.selectedPath != nil)
                    .frame(minHeight: 140)
            }
        }
    }

    @ViewBuilder
    private var top: some View {
        switch store.selection {
        case .workingCopy:
            VStack(alignment: .leading, spacing: 0) {
                // Sits above the list rather than inside it so the list itself stays a plain
                // `List` of sections.
                if let operation = store.operationInProgress {
                    OperationBar(operation: operation)
                } else if let halted = store.haltedSequence {
                    HaltedSequenceBar(halted: halted)
                }
                // The composer is sized by its content; every remaining point of the top half
                // goes to the file list.
                WorkingCopyFileList()
                    .frame(minHeight: 120)
                    .layoutPriority(1)
                Divider()
                CommitComposerView()
            }
            // The file list is as greedy as any `List`, and left alone it takes about three
            // quarters of the pane — mostly empty rows — while the diff, which is where
            // staging actually happens, gets a handful of lines. `VSplitView` places its
            // divider by the children's limits, so capping this one is what hands the rest to
            // the diff. `layoutPriority` on the diff was tried first and moved nothing.
            // The minimum keeps a few file rows and the whole commit box visible.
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
        let showsCommit: Bool = if case .commit = store.selection { true } else { false }
        // A newly selected commit can briefly retain the previous commit's file rows.
        let markedPath = showsCommit && store.diff.contains(where: { $0.displayPath == store.selectedPath })
            ? store.selectedPath : nil
        return List(store.detailFiles, selection: pathBinding) { file in
            HStack(spacing: 6) {
                ChangeBadge(kind: file.staged)
                Text(file.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.leading, showsCommit ? SignatureSelectionCorners.contentInset : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .signatureSelection(markedPath == file.path)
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
