import Foundation
import GitCore

/// Stash writes run under the window’s mutation claim and apply the selected object by SHA.
extension RepositoryStore {

    /// The stash list, newest first (`stash@{0}` first), from the snapshot.
    var stashes: [Stash] { snapshot?.stashes ?? [] }

    // MARK: - Why an action is off

    /// Why Stash Changes… is off right now, or nil when it is available: a sheet is up, an
    /// operation is in progress, another change is running, an intent-to-add entry exists (git
    /// refuses to push one, M 14), or there is nothing to stash. GitCore refuses the first,
    /// third and fourth itself too; this is the explanation before the click.
    var stashBlockedReason: String? {
        guard root != nil, let status = snapshot?.status else { return StashWording.nothingToStash }
        if activeSheet != nil { return StashWording.blockedBySheet }
        if let operation = operationInProgress {
            return StashWording.refusal(.operationInProgress(operation), verb: .stash, stash: nil)
        }
        if isMutating { return StashWording.busy }
        if let reason = StashWording.blockedByConflicts(unmergedPaths, actions: false) { return reason }
        let intentToAdd = status.files.filter(\.isIntentToAdd).map(\.path)
        if !intentToAdd.isEmpty {
            return StashWording.refusal(.intentToAdd(intentToAdd), verb: .stash, stash: nil)
        }
        if status.files.isEmpty { return StashWording.nothingToStash }
        return nil
    }

    /// Why Apply and Keep Stash is off right now, or nil: a sheet is up, an operation is
    /// in progress, another change is running, or a conflict is unresolved (with no operation:
    /// a stash apply's or an Undo Discard's).
    var stashActionBlockedReason: String? {
        if activeSheet != nil { return StashWording.blockedBySheet }
        if let operation = operationInProgress { return StashWording.actionsBlocked(by: operation) }
        if isMutating { return StashWording.busy }
        return StashWording.blockedByConflicts(unmergedPaths, actions: true)
    }

    /// Every path with a `u` record, in the snapshot's order.
    var unmergedPaths: [String] {
        snapshot?.status.files.filter(isUnmerged).map(\.path) ?? []
    }

    /// What the sheet's "Selected files" stashes: the working copy's selected file, with a
    /// rename's original path (a rename is two index entries, and half of one must not stay
    /// staged). Empty when the pane shows no working-copy file.
    var selectedPathsForStash: [String] {
        guard selection == .workingCopy, let selectedPath,
            let file = snapshot?.status.files.first(where: { $0.path == selectedPath })
        else { return [] }
        return [file.path] + (file.originalPath.map { [$0] } ?? [])
    }

    // MARK: - Stash Changes…

    /// Opens the Stash Changes… sheet — the Repository menu's ⌥⌘S and the working copy's
    /// button. Does nothing while `stashBlockedReason` says why not.
    func requestStash() {
        guard stashBlockedReason == nil else { return }
        activeSheet = .stash(selectedPaths: selectedPathsForStash)
    }

    /// The sheet's Stash. `onlySelected` stashes the paths the sheet was opened with
    /// (`stashPaths`); otherwise every change (`stashAll`), untracked files only when asked. An
    /// empty message is git's own `WIP on …` for a full stash, and the files' names for a
    /// path-limited one.
    func confirmStash(message: String, includeUntracked: Bool, onlySelected: Bool) {
        guard case .stash(let selected) = activeSheet else { return }
        guard dismissSheetForMutation() else { return }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        mutate(result: { backend, root in
            try await Self.reportingStash(root: root) {
                if onlySelected {
                    try await backend.stashPaths(
                        selected,
                        message: trimmed.isEmpty
                            ? StashWording.defaultMessage(forPaths: selected) : trimmed,
                        at: root)
                } else {
                    try await backend.stashAll(
                        message: trimmed.isEmpty ? nil : trimmed,
                        includeUntracked: includeUntracked, at: root)
                }
            }
        }, onSuccess: { [self] outcome in
            let text = StashWording.pushOutcome(
                outcome, includeUntracked: includeUntracked, onlySelected: onlySelected)
            switch outcome {
            case .saved(let stash):
                // Sticky, with the way back: apply the filed SHA.
                showStickyNotice(Notice(text: text, actions: [.applyStash(stash)]))
            case .nothingToSave, .emptyEntry, .unconfirmed, .savedWithError:
                showStickyError(text)
            }
        })
    }

    // MARK: - Apply and keep the stash

    func applyStash(_ stash: Stash) {
        if let reason = stashActionBlockedReason {
            // The menu items are off already; a notice's button is not, and a click that does
            // nothing and says nothing reads as a broken button.
            showStickyError(reason)
            return
        }
        mutate(result: { backend, root in
            do {
                let outcome = try await backend.apply(stash, at: root)
                let listed: Bool? = outcome == .applied
                    ? try? await backend.stashes(at: root).contains { $0.sha == stash.sha }
                    : nil
                return (outcome as StashApplyOutcome?, listed)
            } catch StashRefusal.stashListChanged {
                return (nil, nil)
            } catch let refusal as StashRefusal {
                throw StashMessage(text: StashWording.refusal(refusal, verb: .apply, stash: stash))
            }
        }, onSuccess: { [self] outcome, listed in
            guard let outcome else {
                if stickyNotice?.actions.contains(where: {
                    if case .applyStash(let offered) = $0 { offered.sha == stash.sha } else { false }
                }) == true { dismissStickyNotice() }
                showStickyError(StashWording.offeredStashGone)
                return
            }
            let text = StashWording.applyOutcome(outcome, of: stash, listed: listed)
            if outcome == .applied {
                switch Self.stickyNoticeChange(stickyNotice, afterRestoring: stash) {
                case .keep: break
                case .dismiss: dismissStickyNotice()
                case .replace(let notice): showStickyNotice(notice)
                }
                if listed == true { showNotice(text) } else { showStickyError(text) }
            } else {
                showStickyError(text)
            }
        })
    }

    /// A clean apply consumes the recovery action for the same content. An Undo Discard whose record is that entry
    /// would contradict what just happened — refused, or the changes put back twice — so its
    /// receipt goes: the notice with it, or, when Discard All… also moved items to the Trash,
    /// the notice says and undoes only those. By sha, never by position.
    static func stickyNoticeChange(_ notice: Notice?, afterRestoring stash: Stash) -> StickyNoticeChange {
        guard let notice else { return .keep }
        for action in notice.actions {
            switch action {
            case .applyStash(let offered) where offered.sha == stash.sha:
                return .dismiss
            case .undoDiscard(let receipts) where receipts.contains(where: { $0.record?.sha == stash.sha }):
                let rest = receipts.filter { $0.record?.sha != stash.sha && DiscardWording.isUndoable($0) }
                guard !rest.isEmpty else { return .dismiss }
                return .replace(Notice(text: DiscardWording.done(rest), actions: [.undoDiscard(rest)]))
            default:
                continue
            }
        }
        return .keep
    }

    enum StickyNoticeChange: Equatable {
        case keep, dismiss
        case replace(Notice)
    }

    /// Runs `work`, turning GitCore's `StashRefusal` into its sentence. Anything else — git's
    /// own words, such as the exit 128 for a path inside a file/folder swap — goes to the banner
    /// as it is (`describe`).
    static func reportingStash<T>(
        root: URL, _ work: () async throws -> T
    ) async throws -> T {
        do {
            return try await work()
        } catch let refusal as StashRefusal {
            if case .pathTypeChanged(let paths) = refusal {
                throw StashMessage(
                    text: StashWording.typeChanged(
                        paths.map { typeChange(of: $0, under: root) }, verb: .stash, stash: nil))
            }
            throw StashMessage(text: StashWording.refusal(refusal, verb: .stash, stash: nil))
        }
    }

    /// Which shape of file/folder swap `path` is on disk now, read with `lstat` semantics: a
    /// leading component that is no longer a folder, or the path itself now a folder. Neither
    /// (it changed again since GitCore looked) is `.changed`.
    nonisolated static func typeChange(of path: String, under root: URL) -> StashWording.TypeChange {
        let components = path.split(separator: "/").map(String.init)
        var url = root
        for (offset, component) in components.dropLast().enumerated() {
            url = url.appending(path: component)
            guard let type = fileType(url) else { return .changed(path) }
            if type != .typeDirectory {
                return .folderBecameFile(
                    path: path, file: components[...offset].joined(separator: "/"))
            }
        }
        if fileType(root.appending(path: components.joined(separator: "/"))) == .typeDirectory {
            return .fileBecameFolder(components.joined(separator: "/"))
        }
        return .changed(path)
    }

    private nonisolated static func fileType(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    #if DEBUG
        /// The harness's `stashpaths:` step: the sheet as if these files had been selected.
        func debugRequestStash(paths: [String]) {
            guard stashBlockedReason == nil else { return }
            activeSheet = .stash(selectedPaths: paths)
        }
    #endif
}

/// Finding an entry again in the stash list.
enum StashList {
    /// The entry whose sha is `sha`, at the position it has in `stashes` now; nil when it is no
    /// longer listed. By sha only: a position is whatever entry is there now, and an entry
    /// pushed since moves every other one down.
    static func resolve(sha: String, in stashes: [Stash]) -> Stash? {
        stashes.first { $0.sha == sha }
    }
}

/// A stash refusal, in `StashWording`'s sentence, for the banner.
struct StashMessage: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}
