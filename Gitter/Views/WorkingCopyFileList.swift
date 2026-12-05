import GitCore
import SwiftUI

/// The working copy as a single list: what is in the index on top, what is only in the
/// worktree below, with a button on every row that moves the file across.
///
/// A file changed on both sides appears in both sections, so a path alone cannot identify a
/// row; the selection is keyed by `"S:<path>"` / `"U:<path>"` instead, and picking a row also
/// tells the store which side to diff.
struct WorkingCopyFileList: View {
    @Environment(RepositoryStore.self) private var store

    /// Makes the list claim keyboard focus whenever it is clicked.
    ///
    /// Defensive, not a diagnosed fix: after a real click the user saw the row in the
    /// unemphasized grey and Space doing nothing, both of which follow from the list not
    /// holding focus — but *why* was never established, since in-process clicks fail to focus
    /// a stock SwiftUI list too. Delete this if the real cause turns up.
    @FocusState private var isFocused: Bool

    var body: some View {
        List(selection: rowSelection) {
            section(
                title: "Staged",
                staged: true,
                files: store.stagedFiles,
                actionTitle: "Unstage All",
                placeholder: "Nothing staged",
                // `git reset` would drop `MERGE_HEAD` and end the merge behind the user's
                // back — and it does so just as readily once every conflict is resolved. See
                // `RepositoryOperation.blocksUnstaging` for why a pending squash is included.
                actionDisabled: store.operationInProgress?.blocksUnstaging == true,
                actionHelp: store.operationInProgress?.unstagingBlockedHelp,
                action: { store.unstageAll() }
            )
            section(
                title: "Unstaged",
                staged: false,
                files: store.unstagedFiles,
                actionTitle: "Stage All",
                placeholder: "No local changes",
                // During an operation it asks first, naming what would ride into its commit.
                action: { store.requestStageAll() }
            )
        }
        .listStyle(.inset)
        .focused($isFocused)
        // Simultaneous so the row still selects and `primaryAction` still gets its double
        // click; a gesture, since a click on the selected row never reaches the setter below.
        .simultaneousGesture(TapGesture().onEnded { isFocused = true })
        // Staging the selected file moves it to the other section, which deletes the row the
        // selection points at. Both lists are watched because either can be the one the
        // selected path just left; `initial` covers coming back from a commit, where a path
        // selected earlier can be on the other side from whatever `stagedView` still says.
        .onChange(of: store.stagedFiles, initial: true) { followSelection() }
        .onChange(of: store.unstagedFiles) { followSelection() }
        .onKeyPress(.space) { toggleSelected() }
        // ⌫ (Edit ▸ Delete): the selected row's discard, as its context menu offers it. A
        // blocked file says why in the banner — a key has no tooltip.
        .onDeleteCommand { discardSelected() }
        // The row's discard; `primaryAction` is the list's own double-click (and Return)
        // handler, rather than a tap gesture racing the selection: it stages or unstages, and
        // opens focus mode on a conflicted file.
        .contextMenu(forSelectionType: String.self) { keys in
            rowMenu(keys)
        } primaryAction: { keys in
            guard store.workingCopyReview == nil, let key = keys.first, let row = RowKey.parse(key) else { return }
            let files = row.staged ? store.stagedFiles : store.unstagedFiles
            guard let file = files.first(where: { $0.path == row.path }) else { return }
            // A conflicted file opens focus mode on it; its + button and Space still stage it
            // (Mark Resolved).
            switch ResolverShell.primaryAction(for: file) {
            case .openResolver: store.openResolver(at: file.path)
            case .toggle: toggle(file, staged: row.staged)
            }
        }
    }

    // MARK: - Sections and rows

    private func section(
        title: String,
        staged: Bool,
        files: [FileStatus],
        actionTitle: String,
        placeholder: String,
        actionDisabled: Bool = false,
        actionHelp: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Section {
            // macOS caps native Section headers at a single-row height. A nonselectable
            // list row can grow with the wrapped actions while keeping all file rows native.
            sectionActions(title: title, count: files.count, staged: staged, actionTitle: actionTitle,
                           actionDisabled: files.isEmpty || store.isMutating || actionDisabled,
                           actionHelp: actionHelp, action: action)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
                .fixedSize(horizontal: false, vertical: true)
                .selectionDisabled()
            if files.isEmpty {
                Text(placeholder)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            } else {
                ForEach(rows(files, staged: staged)) { row in
                    self.row(row.file, staged: row.staged)
                }
            }
        }
    }

    @ViewBuilder
    private func sectionActions(
        title: String, count fileCount: Int, staged: Bool, actionTitle: String,
        actionDisabled: Bool, actionHelp: String?, action: @escaping () -> Void
    ) -> some View {
        let count = Text("\(title) (\(fileCount))")
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityAddTraits(.isHeader)
        let all = Button(actionTitle, action: action)
            .buttonStyle(.borderless)
            .fixedSize(horizontal: true, vertical: false)
            // A disabled button still shows its tooltip, which is the only place the
            // reason for the gate is written down next to the control itself.
            .disabled(actionDisabled, help: actionHelp)

        if staged {
            // A stash takes both sides. These stay in the first header, on their own
            // line if the wide workspace gives the file list a narrower column.
            let review = Button(WorkingCopyReviewWording.reviewChanges) { store.beginWorkingCopyReview() }
                .buttonStyle(.borderless)
                .disabled(!store.canBeginWorkingCopyReview)
            let stash = Button("Stash…") { store.requestStash() }
                .buttonStyle(.borderless)
                .disabled(store.stashBlockedReason != nil, help: store.stashBlockedReason ?? "Stash Changes… (⌥⌘S)")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    count
                    Spacer(minLength: 8)
                    review
                    stash
                    all
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        count
                        Spacer(minLength: 8)
                        all
                    }
                    HStack(spacing: 8) {
                        review
                        stash
                    }
                }
            }
        } else {
            // Tracked files restored, untracked ones to the Trash, in one sheet.
            let reason = store.discardAllBlockedReason
            let discard = Button(DiscardWording.discardAll) { store.requestDiscardAllUnstaged() }
                .buttonStyle(.borderless)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(reason != nil, help: reason ?? DiscardWording.discardAllHelp)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    count
                    Spacer(minLength: 8)
                    discard
                    all
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        count
                        Spacer(minLength: 8)
                        all
                    }
                    discard
                }
            }
        }
    }

    /// A row's key: the side it is on plus the file's path.
    ///
    /// A file changed on both sides is the *same* `FileStatus` in both sections and
    /// `FileStatus.id` is its path, so the path alone makes the list's two entries collide
    /// and the second one renders as the first (an unstaged row drawn with the staged row's
    /// minus button). Built and taken apart in one place, since the row tag, the selection
    /// binding and the double-click action all have to agree on the format.
    private enum RowKey {
        static func make(_ path: String, staged: Bool) -> String {
            "\(staged ? "S" : "U"):\(path)"
        }

        /// A path may itself contain a colon, so only the first one separates the side.
        static func parse(_ key: String) -> (path: String, staged: Bool)? {
            guard let separator = key.firstIndex(of: ":"), separator != key.startIndex else {
                return nil
            }
            return (String(key[key.index(after: separator)...]), key.first == "S")
        }
    }

    /// One row, identified by its `RowKey`.
    private struct Row: Identifiable {
        let id: String
        let file: FileStatus
        let staged: Bool
    }

    private func rows(_ files: [FileStatus], staged: Bool) -> [Row] {
        files.map { Row(id: RowKey.make($0.path, staged: staged), file: $0, staged: staged) }
    }

    private func row(_ file: FileStatus, staged: Bool) -> some View {
        let blocked = isBlocked(file, staged: staged)
        return HStack(spacing: 6) {
            Button {
                toggle(file, staged: staged)
            } label: {
                Image(systemName: staged ? "minus.circle" : "plus.circle")
            }
            .buttonStyle(.borderless)
            .disabled(store.isMutating || blocked, help: help(staged: staged, blocked: blocked))
            .accessibilityLabel(staged ? "Unstage \(file.path)" : "Stage \(file.path)")

            if let conflict = file.conflict {
                ConflictBadge(file: conflict, sides: store.conflictSides)
            } else {
                ChangeBadge(kind: staged ? file.staged : file.unstaged)
            }

            Text(label(for: file))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        // Full width first, so the empty space to the right of a short path still belongs to
        // the row: clicking and double-clicking it hit the file, not the list's background.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .tag(RowKey.make(file.path, staged: staged))
    }

    private func label(for file: FileStatus) -> String {
        guard let originalPath = file.originalPath else { return file.path }
        return "\(originalPath) → \(file.path)"
    }

    // MARK: - Acting on a row

    /// Whether this row's button moves the file in a direction that would damage the
    /// operation under way. Only the staged side is blocked: staging with "+" is how a
    /// resolution is recorded, which is exactly what the user should be able to do here.
    ///
    /// Keyed on the operation rather than on the file's own conflict state — a resolved file
    /// does not look unmerged any more, and the row cannot say whether its resolution is fully
    /// or only partly staged. `RepositoryOperation.blocksUnstaging` sets out which operations
    /// `git restore --staged` actually damages and why the rule covers each of them whole.
    private func isBlocked(_ file: FileStatus, staged: Bool) -> Bool {
        staged && (store.operationInProgress?.blocksUnstaging == true || store.isUnmerged(file))
    }

    /// The fallback covers only the impossible case of an unmerged file with no operation
    /// reported — a conflict always belongs to one.
    private func help(staged: Bool, blocked: Bool) -> String {
        guard blocked else { return staged ? "Unstage" : "Stage" }
        return store.operationInProgress?.unstagingBlockedHelp
            ?? "Resolve the conflict, then stage the file"
    }

    private func toggle(_ file: FileStatus, staged: Bool) {
        // Also the double-click and space-bar path, which reach the row without its button.
        guard store.workingCopyReview == nil, !store.isMutating, !isBlocked(file, staged: staged) else { return }
        if staged {
            store.unstage(file)
        } else {
            store.stage(file)
        }
    }

    // MARK: - Discarding a row

    /// What a row's discard is called: the staged side takes both layers, an untracked file
    /// goes to the Trash.
    private func discardTitle(_ file: FileStatus, staged: Bool) -> String {
        if staged { return DiscardWording.discardStaged }
        return file.isUntracked ? DiscardWording.moveToTrash : DiscardWording.discardChanges
    }

    /// The row's context menu: Reopen Conflict… where the store found it can be (the selected
    /// file, `reopenablePath`), and its discard, or the item disabled with the reason under it (a
    /// menu item shows no tooltip).
    @ViewBuilder
    private func rowMenu(_ keys: Set<String>) -> some View {
        if keys.count == 1, let key = keys.first, let row = RowKey.parse(key),
            let file = (row.staged ? store.stagedFiles : store.unstagedFiles)
                .first(where: { $0.path == row.path })
        {
            if row.staged, store.reopenablePath == file.path {
                Button(ConflictWording.reopenMenuItem) { store.requestReopen(file.path) }
                    .disabled(store.conflictActionBlockedReason != nil)
                Divider()
            }
            let reason = store.discardBlockedReason(for: file)
            Button(discardTitle(file, staged: row.staged)) { discard(file, staged: row.staged) }
                .disabled(reason != nil)
            if let reason { Text(reason) }
        }
    }

    private func discard(_ file: FileStatus, staged: Bool) {
        guard store.workingCopyReview == nil else { return }
        if staged {
            store.requestDiscardStaged(file)
        } else {
            store.requestDiscardUnstaged([file])
        }
    }

    /// ⌫ on the selected row.
    private func discardSelected() {
        let files = store.stagedView ? store.stagedFiles : store.unstagedFiles
        guard let path = store.selectedPath, let file = files.first(where: { $0.path == path })
        else { return }
        discard(file, staged: store.stagedView)
    }

    /// Space bar stages or unstages the selected row, as in the row's own button.
    private func toggleSelected() -> KeyPress.Result {
        let files = store.stagedView ? store.stagedFiles : store.unstagedFiles
        guard !store.isMutating,
            let path = store.selectedPath,
            let file = files.first(where: { $0.path == path })
        else { return .ignored }
        toggle(file, staged: store.stagedView)
        return .handled
    }

    // MARK: - Selection

    private var rowSelection: Binding<String?> {
        Binding(
            get: {
                store.selectedPath.map { RowKey.make($0, staged: store.stagedView) }
            },
            set: { newValue in
                guard store.workingCopyReview == nil else { return }
                guard let newValue else {
                    // The list also writes nil when the selected *row* is removed, which is
                    // precisely what staging the selected file does — a moment before
                    // `followSelection` can move the selection to the other section. Keeping
                    // the path here makes that a follow rather than a loss; a deselect of a
                    // file that is no longer on either side still clears it.
                    if let path = store.selectedPath, isKnown(path) { return }
                    store.selectPath(nil)
                    return
                }
                guard let (path, staged) = RowKey.parse(newValue) else { return }

                if path == store.selectedPath {
                    // Only the side changed: one diff load, and `select(_:staged:)` would
                    // reload for the path as well.
                    store.showSide(staged: staged)
                } else {
                    store.select(path, staged: staged)
                }
            }
        )
    }

    private func isKnown(_ path: String) -> Bool {
        store.stagedFiles.contains { $0.path == path }
            || store.unstagedFiles.contains { $0.path == path }
    }

    /// Puts `stagedView` on the side that actually has the selected file.
    ///
    /// Runs after every refresh that moved a file between the sections, and once when the
    /// list appears — coming back from a commit, `selectedPath` survives while `stagedView`
    /// may still name the side the file is not on, which would leave the key pointing at a
    /// row that does not exist: nothing highlighted and an empty diff.
    ///
    /// Lives here rather than in the store because it is about which *row* stays highlighted:
    /// the store already drops a path that vanished from the status entirely.
    private func followSelection() {
        guard store.workingCopyReview == nil, let path = store.selectedPath else { return }
        let inStaged = store.stagedFiles.contains { $0.path == path }
        let inUnstaged = store.unstagedFiles.contains { $0.path == path }

        if inStaged && inUnstaged { return }  // still on both sides: leave the current one.
        guard inStaged || inUnstaged else {
            store.selectPath(nil)
            return
        }
        // Exactly one side has it now; follow the file there so the row stays selected and
        // the diff below shows the version that still exists.
        store.showSide(staged: inStaged)
    }
}

/// A conflicted row's badge: git's two letters for the kind (`UU`, `DU`, …), what each side did
/// in its tooltip and for VoiceOver.
struct ConflictBadge: View {
    let file: ConflictedFile
    let sides: SideLabels

    var body: some View {
        Text(ConflictWording.badge(file.kind))
            .font(.system(.caption2, design: .monospaced).weight(.bold))
            .frame(width: 22, height: 16)
            .background(Color.orange.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(.orange)
            .help(ConflictWording.kind(file, sides: sides))
            .accessibilityLabel(ConflictWording.kind(file, sides: sides))
    }
}
