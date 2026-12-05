import AppKit
import Foundation
import GitCore
import GitterSyntax
import Observation

/// What is shown in the detail pane: the working copy, a specific commit, or a stash entry.
enum Selection: Hashable {
    case workingCopy
    case commit(String)
    /// A stash entry, by its sha: its position moves whenever an entry above it is dropped.
    case stash(String)
    /// The changes the compared branch B brings (B3, `RepositoryStore+Compare`): the files and
    /// diff from the comparison's first merge base to B's id. Only while `comparison` is set.
    case comparisonChanges
    /// The commit table's end row (H1, `CommitRow.end`): an id only, never a selection —
    /// `CommitSelection.resolve` drops it and `select` refuses it.
    case historyEnd
}

@Observable @MainActor
final class RepositoryStore {
    private(set) var root: URL?
    private(set) var snapshot: RepoSnapshot?
    private(set) var stashSnapshotVisibilityContext: StashVisibilityContext?
    private(set) var isLoading = false
    private(set) var lastError: String? {
        // Every banner, as it is set — ~13 places assign it — told once (P1 Task 2).
        didSet {
            errorWriteCount += 1
            copyAllChangesOwnsError = false
            tell("banner", lastError, was: oldValue)
        }
    }
    @ObservationIgnored private var errorWriteCount = 0
    @ObservationIgnored private var copyAllChangesOwnsError = false
    private(set) var gitMissing = false
    var selection: Selection = .workingCopy {
        // Whoever writes it — a click, a sidebar row, a fallback, `open()` — the commit set
        // follows: it is the selection's own commit and nothing else unless `selectRows` /
        // `selectCommits` made it a set whose first is this commit.
        didSet {
            if selection != oldValue {
                cancelCopyAllChanges()
                temporarilyRevealedStashSHA = nil
            }
            // A reveal waits for its own commit's row; a selection made elsewhere ends it, so a
            // stale reveal never scrolls the table (H1).
            if let pendingReveal, selection != .commit(pendingReveal) { self.pendingReveal = nil }
            guard case .commit(let sha) = selection else {
                if !selectedCommits.isEmpty { selectedCommits = [] }
                return
            }
            if selectedCommits.first != sha { selectedCommits = [sha] }
        }
    }
    /// The hidden stash Show Copy revealed in this window, until its selection changes.
    var temporarilyRevealedStashSHA: String?
    /// The commits selected in the list, in the order it shows them (`CommitSelection`): the
    /// selection's own commit first — the one the detail pane shows — then the rest of a ⌘- or
    /// ⇧-click set. Empty while the working copy or a stash is selected. What Cherry-Pick and
    /// Revert act on.
    private(set) var selectedCommits: [String] = []

    /// How many commits History reads (H1, `HistoryDepth`): one page when a repository opens,
    /// raised a page by `loadOlderCommits` and to a commit's row by `reveal`, passed to every
    /// snapshot load, and never lowered by a refresh — only `open()` puts it back.
    private(set) var historyDepth = HistoryDepth.page
    /// The commit table's rows for the snapshot on screen, built once per snapshot in
    /// `setSnapshot` (H1). Its graph width only grows until `open()`.
    private(set) var historyRows = HistoryRows.empty
    /// True from a `loadOlderCommits` call until that load lands or fails (H1).
    private(set) var isLoadingOlderCommits = false
    /// The commit a reveal (a sidebar click, Done on a comparison) selected, until the table has
    /// scrolled to its row (`revealHandled`) — or a selection made elsewhere ends it (H1).
    private(set) var pendingReveal: String?
    /// The selected commit's own read (`GitBackend.commit(_:at:)`), for a commit that is neither
    /// loaded nor in the comparison: what its detail header shows (`commitForDetail`). Read by
    /// `loadDetail`, forgotten by `open()`.
    private(set) var detailCommit: Commit?
    /// Owns the reads and selection of the read-only review shown in this window.
    var workingCopyReview: WorkingCopyReviewState?
    var hostedReview: HostedReviewSession?
    var selectedPath: String?
    private(set) var detailFiles: [FileStatus] = []
    /// The selected stash entry's files and diffs, both parts; nil unless a stash is selected
    /// and loaded. See `RepositoryStore+Detail`.
    private(set) var stashContents: StashContents?
    private(set) var diff: [FileDiff] = []
    /// Which side the loaded `diff` came from. `stagedView` flips the instant the user picks a
    /// row, while the matching `git diff` is still running, so for the time in between the two
    /// disagree. Anything that has to describe the diff actually on screen — the hunk buttons'
    /// labels, the direction their patch is applied in — reads this instead of `stagedView`.
    private(set) var diffIsStaged = false
    /// The file status captured with the displayed diff also governs clipboard export.
    private(set) var displayedDiffAllowsClipboardCopy = true
    /// The syntax colours of `diff` (syntax colours Task 3, `RepositoryStore+DiffSyntax`): per
    /// file, per line, ranges relative to the line's `displayText`. Read after `diff` is already
    /// on screen; a file or line that isn't here is drawn plain. `setDiff` keeps a file's entry
    /// only while the new diff holds an equal `FileDiff` (Ruling 7), so it never outlives the
    /// file diff it was read for.
    private(set) var diffSyntax: [FileDiff.ID: [DiffLine.ID: [SyntaxToken]]] = [:]

    /// The selected conflicted file, read for the resolver (`RepositoryStore+Conflicts`): nil
    /// unless the working copy's selected file is unmerged and its read has landed. It can lag
    /// the selection for the moment a read takes, so the views go through `selectedConflict`.
    private(set) var conflictDocument: ConflictDocument?
    /// The selected conflicted file whose read failed (B4 item 4): the resolver shows it, with
    /// git's words, in place of a spinner. Cleared by a read that lands and by another path.
    private(set) var conflictLoadFailure: ConflictLoadFailure?
    /// Where the operation is, read with the document, for the side labels.
    private(set) var conflictProgress: OperationProgress?
    /// The selected file, when it is a resolved conflict that Reopen Conflict… can bring back
    /// (`GitConflictBackend.canReopen`, read when it is selected).
    private(set) var reopenablePath: String?

    /// Focus mode's file and current conflict (`RepositoryStore+Resolver`); nil = the normal
    /// window. The file is also the working copy's selected file, so the conflict read, its
    /// failure state and the whole-file writes are the selected file's.
    private(set) var resolverFocus: ResolverFocus?
    /// Each file's Result, in memory until it is written, discarded or left at Done; kept across
    /// file switches with its undo history, and kept — never written — when something outside
    /// changes it.
    private(set) var resolverDrafts: [String: ResolverDraft] = [:]
    /// Focus mode's whole-file kind on screen: its stages as read with its document, for the side
    /// columns (Ruling 23). Nil until read, after a failed read, and for another file.
    private(set) var resolverWholeFileSides: ResolverWholeFileSides?
    /// The files resolved in focus mode since it opened, in order: listed as Resolved until Done.
    private(set) var resolvedThisSession: [String] = []
    /// The operation focus mode opened under, while it or a draft lasts: its end is noticed once.
    private(set) var resolverOperation: RepositoryOperation?
    /// The operation that ended while focus mode kept drafts from it, until Done: what the
    /// subtitle names (Ruling 24).
    private(set) var resolverEndedOperation: RepositoryOperation?
    /// A move into another file whose draft is still to be read lands on its last conflict
    /// (Previous Conflict) instead of its first.
    private(set) var resolverLandsOnLast = false
    /// A reload ran during one of Gitter's own writes, so the drafts are checked again once the
    /// write is over (`finishMutation`): Gitter's own resolve is not an outside change.
    private(set) var resolverReconcilePending = false
    /// Focus mode's sidebar summaries, per conflicted path (`refreshResolverSummaries`): kept
    /// while focus mode is up, dropped at Done.
    private(set) var resolverSummaries: [String: ResolverSummary] = [:]
    /// The files whose summaries `resolverSummaryTask` is reading.
    private(set) var resolverSummariesReading: [ConflictedFile] = []
    /// The summaries' read (the harness waits on it).
    var resolverSummaryTask: Task<Void, Never>?
    /// A summaries' read is under way: `waitUntilIdle` waits it out, as it does the other reads.
    var isReadingResolverSummaries: Bool { !resolverSummariesReading.isEmpty }
    /// Show Base, remembered in `defaults` under `resolverShowsBaseKey`.
    var showsBase: Bool {
        didSet { defaults.set(showsBase, forKey: Self.resolverShowsBaseKey) }
    }
    static let resolverShowsBaseKey = "resolverShowsBase"

    /// Where the rebase, cherry-pick, revert, merge, squash or `git am` in progress stopped, and
    /// whether Continue and Skip would run (`RepositoryStore+Continue`): read with every snapshot
    /// that shows an operation, and written with it, so the bar never describes another state
    /// than the file list. Nil with no operation.
    private(set) var operationStop: OperationStop?
    /// The stop the composer was last prefilled for (`ComposerPrefill`): a stop prefills an
    /// empty draft once, so a draft the user cleared stays clear.
    private(set) var prefilledStopKey: ComposerPrefill.Stop?
    /// A cherry-pick or revert range git left halted with no operation (`HaltedSequence`): read
    /// with every snapshot that shows none, and shown in the bar's place for as long as git keeps
    /// it — a later `--continue` would drop a commit, so it must not vanish with a banner.
    private(set) var haltedSequence: HaltedSequence?

    /// Which side of the selected file the working copy shows. Written only through `showSide(staged:)`
    /// and `select(_:staged:)`, which also decide whether the diff reloads (once, never twice).
    private(set) var stagedView = false

    /// True while a stage/unstage/commit is running; mutations are serialized behind it and
    /// the UI disables its controls. Claimed and released through `beginMutation()` /
    /// `finishMutation(generation:failure:)`, kept in this file so their write to it stays
    /// `private(set)`.
    private(set) var isMutating = false
    private(set) var isLocalQuitPending = false
    var isRetainedForLocalQuit = false
    @ObservationIgnored weak var localQuitRequest: LocalQuitRequest?
    @ObservationIgnored private var admittingLaneFollowUp = false
    private var localMutation: LocalMutation?
    private var lastLocalMutationOutcome: LocalMutationOutcome?
    @ObservationIgnored private var localMutationSequence = 0
    @ObservationIgnored private var admittingLocalContinuation = false

    var activeLocalMutationID: LocalMutationID? { localMutation?.id }
    var activeLocalMutationActionName: String? { localMutation?.actionName }

    /// Set for a confirmed clipboard apply through its refresh and final banner or notice.
    private(set) var isApplyingClipboardPatch = false

    /// The commit message being written. Stored properties cannot live in an extension, so it
    /// is declared here even though everything that drives it is in `RepositoryStore+Staging`.
    let draft = CommitDraft()

    /// The first mismatch observed for the displayed Pull. A later refresh cannot clear it.
    private(set) var pullReviewFailure: PullReviewError?

    func observePullReview(in latest: RepoSnapshot?) {
        guard let review = pullConfirmation?.review, pullReviewFailure == nil else { return }
        if let latest { pullReviewFailure = review.mismatch(in: latest) }
        else { pullReviewFailure = .unreadable }
    }

    /// Which confirmation or form is on screen. The one piece of store state views are meant to
    /// write: a `.sheet(item:)` binding puts nil back on dismissal. Opening one still goes
    /// through `+BranchSheets`, so the store decides which question gets asked.
    ///
    /// Never on a closed store (`close()`, E2 Task 3): its window is gone but its view tree is not
    /// (M3.2), and a sheet attached there would be one nobody can see or answer — while AppKit
    /// refuses every quit over it (M1.4).
    var activeSheet: BranchSheet? {
        didSet {
            defer {
                if activeSheet?.pullQuestion?.id != oldValue?.pullQuestion?.id {
                    pullReviewFailure = nil
                    observePullReview(in: snapshot)
                }
            }
            guard let sheet = activeSheet else { return }
            if isClosed {
                activeSheet = nil
            } else if hostedReview?.hasOpenSheet == true {
                activeSheet = oldValue
                showStickyError(RemoteWording.sheetNotShown(sheet))
            } else if workingCopyReview != nil {
                // A question requested in the browser can finish preparing after review opens.
                endWorkingCopyReview()
            }
        }
    }

    /// What the draft question on screen (`BranchSheet.discardDrafts`) runs on Discard
    /// (`RepositoryStore+DraftGuard`); kept beside the sheet, since a closure is not `Hashable`,
    /// and run only as the answer to that very question — a sheet closed any other way (Cancel,
    /// a quit closing every sheet, `close()`) runs nothing.
    // internal (not private(set) write): used by +DraftGuard.swift
    @ObservationIgnored var pendingDraftDiscard: PendingDraftDiscard?

    /// Set once by `close()`, when the store's window has closed (E2 Task 3), and never cleared: a
    /// closed window's view tree lives on (M3.2), so nothing may act for its store again — `open()`,
    /// `refresh()`, `scheduleRefresh`, the automatic fetch, a claim of the lane and the harness's
    /// steps all honour it. A write already on the lane still finishes (`close()`).
    private(set) var isClosed = false

    /// True while the store's window is hidden instead of closed, its work still running (E3
    /// Task 5, `WindowRegistry.hide`): not closed — its watcher, lane and change go on, and an open
    /// of its repository brings the window back. Set and cleared only by `WindowRegistry`
    /// (`setHidden`): `hide`, `cameBack`, and the real close (`windowClosed`).
    private(set) var isHidden = false

    // internal (not private(set) write): used by WindowRegistry only
    func setHidden(_ hidden: Bool) {
        isHidden = hidden
        if hidden { cancelCopyAllChanges() }
    }

    /// `laneMessagesToRead` as it was when a hidden window's ending told it in its own alert
    /// (`WindowRegistry`, E3 Task 5 fix round 1); nil until then. A held quit's call-off then
    /// says it no second time, whichever came first — the alert's answer or the quit's Wait
    /// (`QuitGuard.hasWindow`).
    private(set) var laneMessagesTold: Int?

    // internal (not private(set) write): used by WindowRegistry only, as it raises that alert
    func noteLaneMessagesTold() {
        laneMessagesTold = laneMessagesToRead
    }

    /// Told at the end of every `open()` that opened something, with the root before and after (the
    /// same one again for a reopen): the window registry's open-repositories list
    /// (`WindowRegistry.makeStore`). Not observed.
    @ObservationIgnored var onRootChange: ((_ old: URL?, _ new: URL?) -> Void)?

    /// The registry that made this store (`WindowRegistry.makeStore`), which a worktree open is
    /// routed through (Ruling 11); nil for a store made outside one, which then opens in itself.
    @ObservationIgnored weak var registry: WindowRegistry?

    // Emissions are counted even when a mutation publishes the same recovery or warning twice.
    @ObservationIgnored private var noticeWrites = 0
    @ObservationIgnored private var stickyNoticeWrites = 0

    /// A short, non-error message about something that just succeeded ("Fast-forwarded to
    /// feature."). Unlike `lastError` it is never sticky and clears itself after a few seconds.
    private(set) var notice: Notice? {
        didSet {
            noticeWrites += 1
            tell("notice", notice?.text, was: oldValue?.text, changed: notice != oldValue)
        }
    }

    /// A notice that stays until it is dismissed or replaced: one that carries something to act
    /// on, like a pushed branch's pull-request link. Shown under `notice`, and never cleared by
    /// it. Also ends when another repository is opened, and — for one with links — when the
    /// next push or publish starts. See `RepositoryStore+Notices`.
    private(set) var stickyNotice: Notice? {
        didSet {
            stickyNoticeWrites += 1
            tell("sticky", stickyNotice?.text, was: oldValue?.text, changed: stickyNotice != oldValue)
        }
    }

    /// The sticky notice of a revert git could not commit (`HistoryOutcome
    /// .unsignedRevertLeftStaged`), while it may still be the one on screen: it says the revert's
    /// changes are staged, so the first snapshot with nothing staged — committed or discarded —
    /// takes it down (`setSnapshot`). Read by a hidden window's ending (`HiddenReading`).
    private(set) var stagedRevertNotice: Notice?

    /// The auto-clear for `notice`. Bookkeeping only; views must not touch it.
    // internal (not private): used by +Notices.swift's `showNotice(_:)`
    var noticeTask: Task<Void, Never>?

    /// The network lane: the one fetch, pull, push, publish, force push or remote delete that
    /// is running, or nil. See `RepositoryStore+Remotes` for what holds it and for how long.
    private(set) var remoteActivity: RemoteActivity?

    /// Why the last automatic fetch failed, for a quiet mark on the Fetch button. Never a
    /// banner: being offline is normal. Set and cleared by the automatic fetch
    /// (`RepositoryStore+Remotes`), cleared by a manual fetch from every remote that succeeds,
    /// and by opening a repository: it is about the one that was open.
    private(set) var lastAutoFetchFailure: String?

    /// Fetches every remote now and then, quietly. Started by `open()` once the repository's
    /// first snapshot is in, stopped by the next `open()` and by quitting. Reads "Fetch
    /// Automatically" from `defaults`.
    let autoFetchScheduler: AutoFetchScheduler

    /// Set once the user has decided to quit while the lane was busy (`QuitGuard`): from then on
    /// nothing new is started on the lane — not the automatic fetch, not a cancelled write's
    /// follow-up fetch — so the lane can only free, and the app can go.
    private(set) var isTerminating = false

    /// A lane ending's follow-up (`LaneEnding.then`) that was not started because the user had
    /// decided to quit — with the generation it belongs to. Run if the quit is called off
    /// (`endTerminating`): a stopped push's banner says "fetching to find out", and that fetch
    /// must then happen after all.
    private var followUpHeldForQuit: (generation: Int, run: @MainActor () -> Void)?

    /// The banner `QuitGuard` put up when Wait's bound passed with this store's lane still busy
    /// (`showQuitWaitGaveUp`): it is about a wait that ends with the lane, so `finishRemote` takes
    /// it down as it does `laneBusy`'s (final review M3: left up on a hidden window whose write
    /// then went through, it became that window's alert).
    private var quitWaitGaveUpBanner: String?

    /// How many pieces of lane work have ended with something the user has to read: a banner,
    /// a sheet, or a notice that is more than "it worked" (`LaneEnding.mustBeRead`). A count
    /// rather than the text on screen, because the same banner can come back (a second rejected
    /// push reads word for word like the first) and a banner that went up and was replaced is
    /// still one nobody read. `QuitGuard` takes it when it *asks* about a quit and compares
    /// when the lane frees: anything new calls the quit off.
    private(set) var laneMessagesToRead = 0

    /// The last of those, for `QuitGuard`'s log line.
    private(set) var lastLaneMessageToRead: String?

    /// How many claims of the mutation slot (`beginMutation`: a local change, or a lane write
    /// that holds it) have ended with a banner (`finishMutation` with a failure). A count, as
    /// `laneMessagesToRead` is, because a change can fail in the very words of a banner already
    /// up: a hidden window's ending compares it (`HiddenReading`, final review I1).
    private(set) var mutationFailures = 0

    /// The push the server just refused for having commits this branch lacks — the only state
    /// "Force Push…" is reachable from. Cleared by the next mutation or network action.
    private(set) var rejectedPush: RejectedPush?

    /// What the error banner's Stash and Continue would do: set with the banner of a switch,
    /// merge or pull refused over local changes (`finishMutation`), and cleared with it — by ×,
    /// by the next mutation or network action, by another sticky banner, and by `open()`.
    /// Read through `offeredStashAndContinue`, which also checks the banner on screen is still
    /// the one it answers. See `RepositoryStore+StashAndContinue`.
    private(set) var stashAndContinueOffer: StashAndContinueOffer?

    /// The banner `stashAndContinueOffer` was made for, word for word.
    private var stashAndContinueBanner: String?

    /// What the error banner's Ask Again would plan again: set with the banner of a history action
    /// refused because HEAD moved or its plan changed while the sheet was open
    /// (`HistoryActionRefused.retry`, in `finishMutation`), and cleared where
    /// `stashAndContinueOffer` is. Read through `offeredAskAgain`, which also checks the banner on
    /// screen is still the one it answers.
    private(set) var askAgainOffer: PendingBranchAction?

    /// The banner `askAgainOffer` was made for, word for word.
    private var askAgainBanner: String?

    /// The task running the lane's work, so `cancelRemoteActivity()` can cancel it. Bookkeeping
    /// only, views must not touch it.
    // internal (not private): used by +Remotes.swift
    var remoteTask: Task<Void, Never>?

    /// Bumped by every `beginRemote`, so a progress line or a release from an earlier lane can
    /// never land on a later one.
    private(set) var laneToken = 0

    /// A watcher event was dropped while the lane was busy, **after** the lane's own reload was
    /// begun (it is cleared as that reload starts). The reload covers everything before it; an
    /// event after it — a terminal commit in the instant between the reload and the lane
    /// freeing — would otherwise be lost until the next one, so `runOnLane` reloads once more
    /// when this is set. Only a path the lane does not write itself sets it: the lane's own
    /// writes (`FETCH_HEAD`, `refs/remotes/…`) arrive up to the watcher's 0.2 s latency late —
    /// after its reload began — and would otherwise cost every fetch a second reload. Which
    /// paths are "its own" depends on the kind of work (`RepositoryStore.isLaneOwnWrite`).
    private(set) var watcherEventDuringLane = false

    /// Which remotes this session has seen holding which tag (`RemoteTagsSeen`): what the Delete
    /// Tag sheet may name as bringing a tag back (Ruling 2). Written by a tag's push and remote
    /// delete (`RepositoryStore+Tags`), forgotten by `open()` — it is about the repository that
    /// was open.
    private(set) var remoteTagsSeen = RemoteTagsSeen()

    /// The tags deleted while this repository is open (`DeletedTags`): their receipts are the
    /// only way back, so they are kept here — not in the one sticky slot, which any other notice
    /// may take — until restored, back as they were, or `open()`. The sidebar draws each as a
    /// dimmed row with Restore Tag; the delete notice names them all (`recordTagDeleted`).
    private(set) var deletedTags = DeletedTags()

    /// The deleted-tags notice while it may still be the one in the sticky slot: rebuilt as
    /// receipts go (`refreshDeletedTagsNotice`), never brought back once replaced or dismissed.
    private var deletedTagsNotice: Notice?

    /// The sidebar filter's text (B3, `SidebarFilter`). View state hosted here, like
    /// `activeSheet` (B3 Ruling 2): the `.searchable` field binds it directly. It survives
    /// refreshes, is cleared by `open()` — it was about the repository that was open — and is
    /// never persisted.
    var sidebarFilter = ""

    /// What Recent is built from (N1): `.none` until a snapshot's side read lands, again after
    /// `open()`, or after a failed read. Written with the snapshot so Recent and the refs describe
    /// the same moment.
    private(set) var branchActivity = BranchActivity.none

    /// Which sidebar sections, folders and remote groups are folded in this repository (N1).
    /// Loaded by `open()`, which never writes it; the setters in `+Sidebar` do.
    private(set) var sidebarFolding = SidebarFolding()

    /// Whether Stashes lists every entry rather than the newest few. View state, not persisted.
    var showsAllStashes = false

    // internal (not private): used by +Refresh.swift's `loadSnapshot`
    func setBranchActivity(_ activity: BranchActivity) { branchActivity = activity }
    // internal (not private): for +Sidebar.swift's `changeFolding` only
    func replaceSidebarFolding(_ folding: SidebarFolding) { sidebarFolding = folding }

    /// Whether this store's window is wide enough for the toolbar's running item to draw its
    /// progress line (`RemoteActivityItem.showsProgressLine(windowWidth:)`, B4 fix 7). Layout,
    /// hosted here because the toolbar items already read the store and a toolbar item's own
    /// geometry is not the window's. Derived from the window content's width, which `MainWindow`
    /// reports from `onGeometryChange` (`setWindowWidth`), and written only when it flips, so the
    /// item redraws when the window crosses the limit and not on every point of a resize. False
    /// until the first layout.
    private(set) var showsProgressLine = false

    // internal (not private(set) write): used by MainWindow.swift's `onGeometryChange` only
    func setWindowWidth(_ width: CGFloat) {
        let shows = RemoteActivityItem.showsProgressLine(windowWidth: width)
        if shows != showsProgressLine { showsProgressLine = shows }
    }

    /// The worktrees, their changes and this window's among them (B3, `RepositoryStore
    /// +Worktrees`), read after every snapshot and written when that read lands
    /// (`scheduleWorktreeStateRead`, `setWorktreeState`).
    private(set) var worktreeState = WorktreeState()

    /// Two branches compared (B3, `RepositoryStore+Compare`): while set, the commit list column
    /// is in compare mode. One state, read from two ids once; ended by Done, Esc, a sidebar
    /// click and `open()`.
    private(set) var comparison: Comparison?
    /// The files the comparison's changes hold, once read for it (`loadDetail`), or nil: not
    /// read yet, the read failed, or no merge base. Read from the comparison's ids alone, so
    /// they are kept for as long as it is.
    private(set) var comparisonFiles: [FileStatus]?
    /// The refusal banner the last failed comparison put up, so the next comparison that is read
    /// can take exactly that banner down — and no other one (`clearCompareFailure`).
    private var compareFailureBanner: String?

    /// The window's commit search (F1, `RepositoryStore+Search`): while set, the commit list column
    /// shows the search bar and its results instead of the history. Opened by Find Commits; ended
    /// by Esc, the close button, Find Commits with an empty field, Show in History, a sidebar
    /// click, a comparison, `open()` and `close()`. Nil: History shows.
    private(set) var commitSearch: CommitSearchState?
    /// An explicit dismissal of Find hands the keyboard back to the mounted History table.
    private(set) var historyFocusRequest: UUID?
    /// How long typing waits before it searches (F1): a new key in that time replaces the search.
    /// Tests set it to zero.
    var searchDebounce: Duration = .milliseconds(250)

    /// Where git keeps this repository's files for the worktree that is open — its own git
    /// directory and the common one (`RepositoryDirectories`) — read by `open()` for the watcher
    /// and the window title, and by the discard fingerprint. Nil with no repository.
    private(set) var directories: RepositoryDirectories?

    #if DEBUG
        /// How many snapshot loads have run, for the harness's "exactly one refresh when the
        /// lane frees" check.
        private(set) var snapshotLoadCount = 0

        // internal (not private): used by +Refresh.swift's `loadSnapshot()`
        func noteSnapshotLoad() {
            snapshotLoadCount += 1
        }

        /// How many times `historyRows` was built (`setSnapshot`): once per snapshot set (H1).
        private(set) var historyRowsBuilds = 0

        /// How many worktree states have been written, for the harness's `reloadtiming` (B3
        /// final review, I2): the snapshot lands before the worktree state's own read.
        private(set) var worktreeStateWrites = 0

        /// The harness's `autofetchfailed:<reason>` step, so the Fetch item's quiet mark can be
        /// drawn without waiting for a real automatic fetch to fail.
        func debugSetLastAutoFetchFailure(_ reason: String?) {
            lastAutoFetchFailure = reason
        }

        /// How many stores this process has built. Every one must be a registered one
        /// (`storesRegistered`, E2 Task 3): a store built anywhere else is one nobody sees, and it
        /// would still fetch (Task 11).
        private(set) static var storesBuilt = 0

        /// How many of those a `WindowRegistry` made (`makeStore`): one per window, in the app.
        private(set) static var storesRegistered = 0

        // internal (not private): used by WindowRegistry.swift's `makeStore`
        static func noteRegistered() {
            storesRegistered += 1
        }

        /// The DEBUG check, "every store the app builds is a registered one": nil when it holds,
        /// otherwise what is wrong. Pure, so a test can check it over the counts it made.
        static func storeCheck(built: Int, registered: Int) -> String? {
            built == registered ? nil : "\(built - registered) store(s) built outside the window registry"
        }

        /// Which store this is, 1 for the first built: in the `AUTOFETCH` lines, so two
        /// schedules from two stores can be told apart in a log.
        let debugSerial: Int

        static func logStores(_ event: String) {
            let problem = storeCheck(built: storesBuilt, registered: storesRegistered).map { " | \($0)" } ?? ""
            FileHandle.standardError.write(
                Data("STORES built: \(storesBuilt), registered: \(storesRegistered)\(problem) | \(event)\n".utf8))
        }
    #endif

    /// Bumped by every `open()`. Anything loaded or run asynchronously captures it and drops
    /// its result if it no longer matches: comparing `root` is not enough, because reopening
    /// the *same* repository mid-flight leaves the root equal while everything on screen has
    /// been reset.
    private(set) var generation = 0

    /// True while `lastError` holds a message a mutation put there. Such a message outlives
    /// the reloads the mutation itself provokes; see `loadSnapshot()`.
    // Direct writes stay in this file; see `clearSticky()` / `clearErrorUnlessSticky()` below.
    private var errorIsSticky = false
    var stickyError: String? { errorIsSticky ? lastError : nil }

    /// Everything the store can ask git to do: reads, index and commit writes, branch,
    /// checkout and merge writes, the network, the stash, conflicts, the operation in progress
    /// the history actions (cherry-pick, revert, rebase onto), tags, the remotes'
    /// housekeeping (B2), comparing two branches and worktrees (B3). Twelve protocols so a fake
    /// can implement any one on its own.
    typealias Backend = any GitBackend & GitWorkingCopyBackend & GitBranchBackend & GitRemoteBackend
        & GitStashBackend & GitConflictBackend & GitOperationBackend & GitHistoryBackend
        & GitTagBackend & GitRemoteAdminBackend & GitCompareBackend & GitWorktreeBackend

    let backend: Backend
    // internal (not private): used by +Opening.swift's `checkGitAvailability()`
    let gitPath: String
    /// Where a discard puts untracked items: the user's Trash. A seam, like `backend`.
    // internal (not private): used by +Discard.swift
    let trasher: any Trasher
    /// Where everything the app remembers is read and written — the last repository, the merge
    /// and pull modes, "Fetch Automatically" (through `autoFetchScheduler`), the sidebar's
    /// folding per repository (`SidebarFolding`). `.standard` in the
    /// app (`AppModel`); a scratch suite under test, so a test never touches the user's own.
    // internal (not private): used by +Opening.swift, +BranchState.swift, +Branches.swift,
    // +RemoteSheets.swift, +Sidebar.swift and the DEBUG hooks
    let defaults: UserDefaults
    let stashVisibility: StashVisibility

    private var watcher: RepositoryWatcher?
    // internal (not private), bookkeeping only, views must not touch this: used by +Refresh.swift
    var refreshTask: Task<Void, Never>?
    // internal (not private), bookkeeping only, views must not touch this: used by +Detail.swift
    var detailTask: Task<Void, Never>?
    // internal (not private), bookkeeping only, views must not touch this: used by +Detail.swift
    var diffTask: Task<Void, Never>?
    /// The pending Copy All Changes export for this selection.
    @ObservationIgnored var copyAllChangesTask: Task<Void, Never>?
    /// The read and colouring of the diff on screen (`loadDiffSyntax`); `setDiff` cancels it.
    // internal (not private), bookkeeping only, views must not touch this: used by +DiffSyntax.swift
    var diffSyntaxTask: Task<Void, Never>?
    // internal (not private), bookkeeping only, views must not touch this: used by +Conflicts.swift
    var conflictTask: Task<Void, Never>?
    // internal (not private), bookkeeping only, views must not touch this: used by +Compare.swift
    var compareTask: Task<Void, Never>?
    /// The reveal's row read and the deep load after it (H1, `RepositoryStore+Depth`); a new
    /// reveal and `open()` cancel it.
    // internal (not private), bookkeeping only, views must not touch this: used by +Depth.swift
    var revealTask: Task<Void, Never>?
    /// The one commit search running, debouncing or reading (F1, `RepositoryStore+Search`); a new
    /// query or mode, Stop, leaving search, `open()` and `close()` cancel it.
    // internal (not private), bookkeeping only, views must not touch this: used by +Search.swift
    var searchTask: Task<Void, Never>?
    /// The worktree state's read (B3 final review, I2), started after a snapshot lands and
    /// cancelled by `open()`; `worktreeReadSchedule` says when one starts and whether it is written.
    // internal (not private), bookkeeping only, views must not touch this: used by +Worktrees.swift
    var worktreeReadTask: Task<Void, Never>?
    // internal (not private), bookkeeping only, views must not touch this: used by +Worktrees.swift
    var worktreeReadSchedule = WorktreeReadSchedule()
    /// The Remove Worktree sheet's check (B3 Task 5), cancelled when the sheet closes.
    // internal (not private), bookkeeping only, views must not touch this: used by +Worktrees.swift
    var worktreeCheckTask: Task<Void, Never>?
    /// The most recently scheduled snapshot load; new ones chain behind it. See `refresh()`.
    // internal (not private), bookkeeping only, views must not touch this: used by +Refresh.swift
    var lastRefresh: Task<String?, Never>?
    /// True while a chained load exists that has not begun reading git yet.
    // internal (not private), bookkeeping only, views must not touch this: used by +Refresh.swift
    var refreshIsQueued = false

    // internal (not private): used by RepositoryStore+Opening.swift's `lastRepositoryToReopen(in:)`
    static let lastRepositoryPathKey = "lastRepositoryPath"

    /// Where this store's banners and notices are told, and — through it — the registry's lines
    /// about its window (`WindowRegistry`): the app's log (`AppLog.events`), or nowhere (P1 Task 2).
    let eventLog: EventLog

    init(
        backend: Backend = CLIGitBackend(),
        gitPath: String = "/usr/bin/git",
        trasher: any Trasher = FileManagerTrasher(),
        defaults: UserDefaults,
        eventLog: EventLog = .none,
        stashVisibility: StashVisibility? = nil
    ) {
        self.backend = backend
        self.gitPath = gitPath
        self.trasher = trasher
        self.defaults = defaults
        self.eventLog = eventLog
        self.stashVisibility = stashVisibility ?? StashVisibility(defaults: defaults)
        showsBase = defaults.bool(forKey: Self.resolverShowsBaseKey)
        autoFetchScheduler = AutoFetchScheduler.fromEnvironment(defaults: defaults)
        #if DEBUG
            Self.storesBuilt += 1
            debugSerial = Self.storesBuilt
        #endif
    }

    /// `kind <root>: <text>` to the event log, when `text` is a new value: non-nil, and not what
    /// was there before (`changed`, for a notice compared whole).
    private func tell(_ kind: String, _ text: String?, was old: String?, changed: Bool? = nil) {
        guard let text, changed ?? (text != old) else { return }
        eventLog.writeDetail(text, kind: kind, repositoryPath: root?.path)
    }

    // MARK: - Opening

    func open(_ url: URL) {
        // A closed window's store opens nothing again (RF3): its window is gone.
        guard !isClosed, !isLocalQuitPending || root == nil, !refuseHostedReviewInterruption() else { return }
        guard !isApplyingClipboardPatch else {
            showStickyError(ClipboardPatchWording.openWhileApplying)
            return
        }
        if activeLocalMutationID != nil {
            showStickyError(RemoteWording.mutationBusy)
            return
        }
        // Once git itself is confirmed missing, no repository can be opened. Keep the banner
        // up instead of letting a reopen quietly clear it — and if the user dismissed it since,
        // put it back so "Open Repository…" doesn't silently do nothing.
        guard !gitMissing else {
            lastError = Self.gitMissingMessage(at: gitPath)
            // Sticky, like a mutation's own message: a repository may already be open, and its
            // watcher-driven reload succeeds and would clear this a fraction of a second later.
            errorIsSticky = true
            return
        }

        // A push, publish, force push or delete on a remote cannot be abandoned quietly:
        // cancelling it leaves the server in an unknown state, and the sentence that says so —
        // and the fetch that finds out — belong to *this* repository, which is about to be
        // replaced on screen. So opening another one waits: the user can Stop the write (and
        // read what that means here) and then open. A fetch or a pull's fetch writes nothing on
        // the server and is still cancelled below.
        if let remoteActivity, remoteActivity.isWrite {
            lastError = RemoteWording.openRefusedDuringWrite(remoteActivity)
            errorIsSticky = true
            return
        }

        let standardized = url.standardizedFileURL
        let previousRoot = root
        if let refusal = Self.notARepository(url) {
            lastError = refusal
            errorIsSticky = true
            return
        }

        cancelWorkingCopyReview()
        cancelHostedReview()
        watcher?.stop()
        watcher = nil

        refreshTask?.cancel()
        detailTask?.cancel()
        diffTask?.cancel()
        cancelCopyAllChanges()
        diffSyntaxTask?.cancel()
        conflictTask?.cancel()
        compareTask?.cancel()
        revealTask?.cancel()
        revealTask = nil
        searchTask?.cancel()
        searchTask = nil
        // `lastRefresh` is deliberately left in place: a load still in flight for the old root
        // writes nothing (it re-checks `root` before it lands), and keeping the chain intact
        // keeps this repository's first load from overlapping it.

        // Reset all repository-derived state so nothing from the previous repository lingers
        // on screen (or gets raced against) while the new repository's first snapshot loads.
        snapshot = nil
        stashSnapshotVisibilityContext = nil
        // History opens at one page, with a graph column sized afresh (H1). The load-more's own
        // clearing is generation-guarded and will never run for this repository, as with
        // `isMutating` below.
        historyDepth = HistoryDepth.page
        historyRows = .empty
        isLoadingOlderCommits = false
        detailCommit = nil
        detailFiles = []
        stashContents = nil
        setDiff([], staged: stagedView)
        setConflict(nil, progress: nil)
        setConflictLoadFailure(nil)
        reopenablePath = nil
        // Focus mode and its drafts are this repository's (asking first is the caller's).
        resolverFocus = nil
        resolverDrafts = [:]
        resolverWholeFileSides = nil
        resolvedThisSession = []
        resolverOperation = nil
        resolverEndedOperation = nil
        resolverLandsOnLast = false
        resolverReconcilePending = false
        resolverSummaryTask?.cancel()
        resolverSummaries = [:]
        resolverSummariesReading = []
        operationStop = nil
        prefilledStopKey = nil
        haltedSequence = nil
        selection = .workingCopy
        pendingReveal = nil
        selectedPath = nil
        lastError = nil
        errorIsSticky = false
        // A question asked about the previous repository ("delete this unmerged branch?") must
        // never be answered against this one, and its notice is about a repository nobody is
        // looking at any more.
        activeSheet = nil
        // A worktree removal's check is about the repository being left.
        worktreeCheckTask?.cancel()
        dismissNotice()
        // Its link or its undo is for the repository being left.
        stickyNotice = nil
        // A half-written message belongs to the repository it was written for, and a mutation
        // in flight can only be for the old one.
        draft.reset()
        // Released here and not left to the mutation itself: the generation below makes its
        // `finishMutation` stale, and a stale one returns early — so without this the flag
        // would stay set for the new repository and every button would stay disabled.
        isMutating = false
        localMutation = nil
        lastLocalMutationOutcome = nil
        // A transfer for the previous repository is of no use to this one, and its lane must not
        // make this one's Fetch and Push read "busy". Its task drops its own result on the
        // generation below.
        remoteTask?.cancel()
        remoteTask = nil
        remoteActivity = nil
        rejectedPush = nil
        clearStashAndContinueOffer()
        clearAskAgainOffer()
        remoteTagsSeen = RemoteTagsSeen()
        deletedTags = DeletedTags()
        deletedTagsNotice = nil
        // The filter was typed for the repository being left (B3 Ruling 2), and its worktrees
        // are not this one's.
        sidebarFilter = ""
        branchActivity = .none
        showsAllStashes = false
        sidebarFolding = SidebarFolding.load(from: defaults, root: standardized)
        worktreeState = WorktreeState()
        // A worktree read in flight is the repository being left's (B3 final review, I2).
        worktreeReadTask?.cancel()
        worktreeReadTask = nil
        worktreeReadSchedule.reset()
        // A comparison is of this repository's branches (B3): opening another ends it.
        comparison = nil
        comparisonFiles = nil
        compareFailureBanner = nil
        // So is a commit search, of this repository's history (F1).
        commitSearch = nil
        historyFocusRequest = nil
        // The automatic fetch belongs to the repository it fetches: the old one's schedule
        // stops here, and its mark says nothing about this one. This one's starts once its first
        // snapshot is in (below), so the first tick can see whether it has a remote at all.
        autoFetchScheduler.stop()
        lastAutoFetchFailure = nil
        // Everything in flight for the previous repository — including a reopen of this very
        // path — is now stale and will drop its result.
        generation += 1

        root = standardized
        defaults.set(standardized.path, forKey: Self.lastRepositoryPathKey)
        // Neither a test's scratch folder nor a harness's fixture is one of the user's recent
        // repositories (B3 Ruling 7): that list lives outside the defaults.
        let environment = ProcessInfo.processInfo.environment
        switch Self.openRecentRefusal(testHost: TestHost.isRunningTests, environment: environment) {
        case nil: NSDocumentController.shared.noteNewRecentDocumentURL(standardized)
        case .testHost: break
        case .scriptedLaunch:
            #if DEBUG
                DebugLaunchHooks.log("launch guard: \(standardized.lastPathComponent) is not added to Open Recent")
            #endif
            break
        }

        // A linked worktree's HEAD, index and refs are outside its root (R28): the watcher is
        // given where they are (`RepositoryWatcher.paths`).
        directories = RepositoryDirectories.resolve(root: standardized)
        watcher = RepositoryWatcher(paths: RepositoryWatcher.paths(root: standardized, directories: directories)) {
            [weak self] paths in
            self?.scheduleRefresh(changed: paths)
        }

        let openedGeneration = generation
        Task {
            await refresh()
            guard generation == openedGeneration, !isTerminating, !isClosed else { return }
            autoFetchScheduler.start(for: self)
        }

        onRootChange?(previousRoot, standardized)
    }

    /// The window showing this store has closed (`WindowRegistry.windowClosed`, E2 Task 3). A
    /// closed window keeps its view tree and its store (M3.2), so everything that would go on
    /// working for it is stopped here: the file watcher, the automatic fetch's schedule, every read
    /// in flight — the reloads, the detail, diff, conflict, comparison, search and worktree reads, a
    /// read on the network lane — and the sheet, the search and the notices go. From here on
    /// `isClosed` stops anything new.
    ///
    /// **A write on the lane is let finish** (a push, a publish, a delete on a remote): cancelling
    /// it would leave the server in a state nobody is told about. Nor is `generation` bumped while
    /// one runs — the write's own completion must still free the lane (`finishRemote` drops a stale
    /// lane's release), or the store would never leave the registry and `QuitGuard` would wait on it
    /// for good. With the lane free, the bump makes anything else in flight drop its result.
    func close() {
        guard !isClosed, !refuseHostedReviewInterruption() else { return }
        isClosed = true
        lastLocalMutationOutcome = nil
        cancelWorkingCopyReview()
        cancelHostedReview()
        watcher?.stop()
        watcher = nil
        refreshTask?.cancel()
        refreshTask = nil
        detailTask?.cancel()
        diffTask?.cancel()
        cancelCopyAllChanges()
        diffSyntaxTask?.cancel()
        conflictTask?.cancel()
        compareTask?.cancel()
        revealTask?.cancel()
        revealTask = nil
        // A search writes nothing, so it is cancelled with nothing to ask (F1) — here, as well as
        // refused by `isClosed` when it lands, since the generation below is not bumped while a
        // write holds the lane.
        searchTask?.cancel()
        searchTask = nil
        commitSearch = nil
        worktreeReadTask?.cancel()
        worktreeReadTask = nil
        worktreeCheckTask?.cancel()
        autoFetchScheduler.stop()
        activeSheet = nil
        dismissNotice()
        stickyNotice = nil
        if let remoteActivity, !remoteActivity.isWrite { cancelRemoteActivity() }
        if remoteActivity == nil {
            generation += 1
            localMutation = nil
        }
    }

    /// Whether the file watcher is running: from `open()` until the next one, or `close()`.
    var isWatching: Bool { watcher != nil }

    // MARK: - Selection

    func select(_ newSelection: Selection) {
        // The end row is an id, never a selection (H1).
        guard newSelection != .historyEnd else { return }
        // Another entry's files must not stand under this one's header while it loads.
        if newSelection != selection { stashContents = nil }
        selection = newSelection
        setDiff([], staged: stagedView)
        loadDetail()
    }

    /// The commit list's selection changed to `rows` (`CommitSelection.resolve`): the detail
    /// pane moves to the first selected commit — or to the working copy — and the set is kept in
    /// the order `shown`. An empty set changes nothing.
    func selectRows(_ rows: Set<Selection>, shown: [Selection]) {
        // The history table's write, and the search results' (`SearchListView`). In compare mode
        // the history table is still there, under the comparison (`CommitListView`, final fix
        // wave I1), and a key that reaches it must not move the selection off the comparison.
        // Under search results its writes are dropped in its binding, so a write while they show
        // is theirs.
        guard comparison == nil else { return }
        let previous = CommitSelection.table(selection: selection, commits: selectedCommits)
        guard let resolved = CommitSelection.resolve(rows, previous: previous, shown: shown) else {
            return
        }
        apply(resolved)
        if showsSearchResults { notePickedResult() }
    }

    /// Selects `shas` as a set, ordered as `shown` (the log's order; nil reads it from the
    /// snapshot). The debug harness's `selectcommits:` step.
    func selectCommits(_ shas: [String], shown: [String]? = nil) {
        let order = (shown ?? snapshot?.commits.map(\.sha) ?? []).map(Selection.commit)
        guard let resolved = CommitSelection.resolve(Set(shas.map(Selection.commit)), previous: [], shown: order)
        else { return }
        apply(resolved)
    }

    private func apply(_ resolved: CommitSelection.Resolved) {
        // The set first, so `selection`'s `didSet` finds its commit at the front and keeps it.
        selectedCommits = resolved.commits
        if resolved.detail != selection { select(resolved.detail) }
    }

    func selectPath(_ path: String?) {
        selectedPath = path
        loadDiff()
    }

    /// Shows the staged or unstaged side of the selected file — the views' and the harness's only
    /// way to change it. One diff load when the side changes, none when it does not.
    func showSide(staged: Bool) {
        guard staged != stagedView else { return }
        stagedView = staged
        guard selection == .workingCopy, selectedPath != nil else { return }
        loadDiff()
    }

    /// Selects `path` on `staged`'s side in one step: one diff load, not the side's and then the path's.
    func select(_ path: String, staged: Bool) {
        stagedView = staged
        selectPath(path)
    }

    // MARK: - State mutators for other files
    // Narrow setters for `private(set)` state whose writer lives in another file. Each pairs
    // with exactly the caller(s) named below; nothing else should call these.

    /// internal (not private(set) write): used by +Opening.swift's `checkGitAvailability()`
    func setGitMissing(_ value: Bool) {
        gitMissing = value
    }

    /// internal (not private(set) write): used by +Refresh.swift
    func setSnapshot(_ newSnapshot: RepoSnapshot?, stashVisibilityContext: StashVisibilityContext? = nil) {
        snapshot = newSnapshot
        stashSnapshotVisibilityContext = stashVisibilityContext
        observePullReview(in: newSnapshot)
        dismissStalePullOffer(in: newSnapshot)
        // The rows once per snapshot (H1). The width before is this repository's: `open()` set
        // `historyRows` back to `.empty`, so the graph column only grows while the root stays.
        historyRows = HistoryRows.build(newSnapshot, previousWidth: historyRows.graphWidth)
        #if DEBUG
            historyRowsBuilds += 1
        #endif
        endStagedRevertNoticeIfDone()
        // A deleted tag back exactly as it was — a fetch brought it back — needs no restore.
        if deletedTags.pruningTagsBack(newSnapshot?.refs.tags ?? []) { refreshDeletedTagsNotice() }
        // Here rather than in `+Refresh` because this is the one place the snapshot is written,
        // and "an operation has begun" is only ever learned from a new one. See
        // `reconcileAmendWithOperation` for why a ticked Amend cannot be left ticked.
        reconcileAmendWithOperation()
    }

    /// Shows `notice` as the staged revert's (`stagedRevertNotice`) — through `show(_:)`, so it
    /// has no button of its own and does not push out a sticky notice that has one. Shown in the
    /// fading slot then, it is nothing this store takes down later.
    /// internal (not private(set) write): used by +History.swift's `confirmHistoryAction`
    func showStagedRevertNotice(_ notice: Notice) {
        show(notice)
        stagedRevertNotice = stickyNotice == notice ? notice : nil
    }

    private func endStagedRevertNoticeIfDone() {
        guard let shown = stagedRevertNotice else { return }
        // Dismissed or replaced since: no longer this notice's slot to clear.
        guard stickyNotice == shown else {
            stagedRevertNotice = nil
            return
        }
        guard let files = snapshot?.status.files, !files.contains(where: { $0.staged != nil }) else {
            return
        }
        stickyNotice = nil
        stagedRevertNotice = nil
    }

    /// internal (not private(set) write): used by +Worktrees.swift's `scheduleWorktreeStateRead()`,
    /// when the worktrees read after a snapshot land (B3 final review, I2).
    func setWorktreeState(_ state: WorktreeState) {
        worktreeState = state
        #if DEBUG
            worktreeStateWrites += 1
        #endif
    }

    /// Starts, replaces or (nil) ends the comparison; its files go with it.
    /// internal (not private(set) write): used by +Compare.swift
    func setComparison(_ newComparison: Comparison?) {
        if selection == .comparisonChanges, newComparison != comparison { cancelCopyAllChanges() }
        comparison = newComparison
        comparisonFiles = nil
    }

    /// A comparison was refused: its sentence goes up as a sticky banner, remembered as the
    /// comparison's own. internal (not private(set) write): used by +Compare.swift
    func showCompareFailure(_ message: String) {
        showStickyError(message)
        compareFailureBanner = lastError
    }

    /// A comparison was read: the refusal of an earlier attempt is out of date, and comes down —
    /// only while it is still the banner on screen. internal: used by +Compare.swift
    func clearCompareFailure() {
        if let banner = compareFailureBanner, lastError == banner {
            lastError = nil
            errorIsSticky = false
        }
        compareFailureBanner = nil
    }

    /// Opens, changes or (nil) ends the commit search (F1).
    /// internal (not private(set) write): used by +Search.swift
    func setCommitSearch(_ state: CommitSearchState?, requestingHistoryFocus: Bool = false) {
        commitSearch = state
        if requestingHistoryFocus { historyFocusRequest = UUID() }
    }

    /// internal (not private(set) write): used by +Detail.swift, with the files read for
    /// `comparison` while it is still the one on screen
    func setComparisonFiles(_ files: [FileStatus]?) {
        comparisonFiles = files
    }

    /// internal (not private(set) write): used by +Depth.swift's `loadOlderCommits` and `reveal`
    func setHistoryDepth(_ depth: Int) {
        historyDepth = depth
    }

    /// internal (not private(set) write): used by +Depth.swift's `loadOlderCommits`
    func setLoadingOlderCommits(_ value: Bool) {
        isLoadingOlderCommits = value
    }

    /// internal (not private(set) write): used by +Depth.swift's `reveal` and `revealHandled`.
    /// Written after the selection, so `selection`'s `didSet` has run.
    func setPendingReveal(_ sha: String?) {
        pendingReveal = sha
    }

    /// internal (not private(set) write): used by +Detail.swift, with the selected commit's own read
    func setDetailCommit(_ commit: Commit?) {
        detailCommit = commit
    }

    /// internal (not private(set) write): used by +Refresh.swift
    func setLoading(_ value: Bool) {
        isLoading = value
    }

    /// internal (not private(set) write): used by +Detail.swift
    func setDetailFiles(_ files: [FileStatus]) {
        detailFiles = files
    }

    /// internal (not private(set) write): used by +Detail.swift
    func setStashContents(_ contents: StashContents?) {
        stashContents = contents
    }

    /// internal (not private(set) write): used by +Notices.swift's `fade(_:)`/
    /// `dismissNotice()`, which own the auto-clear timing.
    func setNotice(_ newNotice: Notice?) {
        notice = newNotice
    }

    /// internal (not private(set) write): used by +Notices.swift's `show(_:)`,
    /// `showStickyNotice(_:)` and `dismissStickyNotice()`.
    func setStickyNotice(_ newNotice: Notice?) {
        stickyNotice = newNotice
    }

    /// internal (not private(set) write): used by +Refresh.swift, +Detail.swift, +Errors.swift
    /// and +Opening.swift
    func setError(_ message: String?) {
        lastError = message.map(DiagnosticRedaction.prose)
    }

    /// Clears `errorIsSticky` without touching `lastError`: what the original, unsplit code
    /// wrote as a bare `errorIsSticky = false` next to a `lastError` write it made its own way.
    /// internal (not private(set) write): used by +Refresh.swift, +Detail.swift, +Errors.swift
    func clearSticky() {
        errorIsSticky = false
    }

    func showCopyAllChangesError(_ message: String) {
        showStickyError(message)
        copyAllChangesOwnsError = true
    }

    func clearCopyAllChangesError() {
        guard copyAllChangesOwnsError else { return }
        setError(nil)
        clearSticky()
    }

    /// The `if !errorIsSticky { lastError = nil }` a successful snapshot load does; the read has
    /// to move here too since `errorIsSticky` is only readable from this file.
    /// internal (not private(set) write): used by +Refresh.swift's `loadSnapshot()`
    func clearErrorUnlessSticky() {
        if !errorIsSticky {
            lastError = nil
        }
    }

    // MARK: - Mutation bookkeeping

    private struct LocalMutation {
        let id: LocalMutationID
        let actionName: String?
        var recoveryNotice: Notice?
    }

    func runLaneFollowUp(_ followUp: () -> Void, fromPull: Bool) {
        localQuitRequest?.captureOutcomes()
        let errorBefore = errorWriteCount
        admittingLaneFollowUp = true
        followUp()
        admittingLaneFollowUp = false
        if fromPull, let localQuitRequest {
            localQuitRequest.trackMutation(in: self, fromPull: true)
            if errorWriteCount != errorBefore, let lastError { noteLaneMessageToRead(lastError) }
        }
    }

    func setLocalQuitPending(_ pending: Bool) {
        isLocalQuitPending = pending
        if !pending {
            lastLocalMutationOutcome = nil
            resumeQuitFollowUpIfAllowed()
        }
    }

    func localMutationOutcome(for id: LocalMutationID) -> LocalMutationOutcome? {
        guard lastLocalMutationOutcome?.id == id else { return nil }
        return lastLocalMutationOutcome
    }

    func beginLocalCommand(
        actionName: String? = nil, applyingClipboardPatch: Bool = false, preparingOnly: Bool = false
    ) -> (generation: Int, localID: LocalMutationID?)? {
        guard let generation = beginMutation(applyingClipboardPatch: applyingClipboardPatch) else { return nil }
        if admittingLocalContinuation, let localMutation {
            admittingLocalContinuation = false
            return (generation, localMutation.id)
        }
        if preparingOnly { return (generation, nil) }
        return (generation, newLocalMutation(actionName: actionName))
    }

    private func newLocalMutation(actionName: String?) -> LocalMutationID {
        localMutationSequence += 1
        let id = LocalMutationID(generation: generation, sequence: localMutationSequence)
        localMutation = LocalMutation(id: id, actionName: actionName)
        lastLocalMutationOutcome = nil
        return id
    }

    func dismissSheetForMutation() -> Bool {
        guard !isLocalQuitPending else { return false }
        activeSheet = nil
        return true
    }

    func finishLocalMutation(
        _ id: LocalMutationID, failure: Error?, refreshFailure: String?, acknowledgment: String? = nil, laneNotice: Notice? = nil,
        onSuccess: (() -> Void)? = nil, followUp: (() -> Void)? = nil
    ) {
        guard let active = localMutation, active.id == id, generation == id.generation else { return }
        if isClosed {
            finishMutation(generation: id.generation, failure: failure)
            localMutation = nil
            return
        }
        let priorErrorWrites = errorWriteCount
        let priorNotice = noticeWrites
        let priorStickyNotice = stickyNoticeWrites
        let priorSheet = activeSheet

        if failure == nil { onSuccess?() }
        finishMutation(generation: id.generation, failure: failure)

        if let followUp, refreshFailure == nil || !isLocalQuitPending {
            if stickyNoticeWrites != priorStickyNotice { localMutation?.recoveryNotice = stickyNotice }
            // Only the already-authorized synchronous retry can reclaim this identity.
            admittingLocalContinuation = true
            followUp()
            admittingLocalContinuation = false
            if isMutating { return }
        }

        defer { localMutation = nil }
        guard isLocalQuitPending else { return }
        let newNotice = noticeWrites != priorNotice ? notice : nil
        let newStickyNotice = stickyNoticeWrites != priorStickyNotice ? stickyNotice : nil
        let recovery = newStickyNotice ?? active.recoveryNotice ?? laneNotice.flatMap { $0.keep || !$0.actions.isEmpty ? $0 : nil }
        let confirmation = activeSheet != priorSheet ? activeSheet : nil
        let message = errorWriteCount != priorErrorWrites ? lastError : nil
        let operation = operationPlaceSentence ?? (hasUnmergedFiles ? LocalMutationWording.unresolvedConflicts : nil)
        let requiresAttention = laneNotice?.tone == .warning || message != nil || refreshFailure != nil || confirmation != nil || operation != nil
            || newNotice?.tone == .warning || newNotice?.keep == true || recovery?.tone == .warning
            || recovery?.keep == true || recovery?.actions.isEmpty == false
        let resultText = [refreshFailure == nil ? nil : acknowledgment, message, refreshFailure.map(LocalMutationWording.refreshFailed)]
            .compactMap { $0 }.joined(separator: "\n")
        lastLocalMutationOutcome = LocalMutationOutcome(
            id: id, actionName: active.actionName,
            disposition: requiresAttention ? .needsAttention : .completed,
            resultText: resultText.isEmpty ? (operation ?? laneNotice?.text ?? newNotice?.text ?? recovery?.text ?? acknowledgment) : resultText,
            recoveryNotice: recovery, confirmation: confirmation)
    }

    /// Claims the store for one git write, returning the generation to hand back to
    /// `finishMutation`, or nil when it cannot be claimed: no repository, or a mutation is
    /// already running (mutations are serialized, which is also what disables the buttons).
    ///
    /// This pair exists so the setters of `isMutating` and `lastError` can stay private while
    /// the staging API lives in another file, where `private(set)` would not reach.
    // internal (not private): used by +Staging.swift's `mutate()`
    func beginMutation(applyingClipboardPatch: Bool = false) -> Int? {
        guard root != nil, !isClosed, !isMutating, !isLocalQuitPending || admittingLocalContinuation || admittingLaneFollowUp else { return nil }
        isMutating = true
        isApplyingClipboardPatch = applyingClipboardPatch
        if selection == .workingCopy { cancelCopyAllChanges() }
        // "Force Push…" answers the refusal of *that* push. Once anything else has happened the
        // branch may not be where it was, and the banner offering it goes with it.
        rejectedPush = nil
        // Stash and Continue answers the refusal on screen, which this attempt supersedes —
        // and it is itself a mutation, which must not find its own offer still up. Ask Again too.
        clearStashAndContinueOffer()
        clearAskAgainOffer()
        // A new attempt supersedes the last one's message: it has been read or ignored by
        // now, and nothing should keep protecting it from the reloads that follow.
        if errorIsSticky {
            lastError = nil
            errorIsSticky = false
        }
        // Same for a success notice, which would otherwise sit next to this attempt's banner
        // claiming the previous action worked — true, but read as if it were about this one.
        dismissNotice()
        return generation
    }

    /// Releases the claim `beginMutation()` made, showing `failure` in the banner if there was
    /// one. A stale generation means `open()` has already reset everything this would write.
    /// internal (not private): used by +Staging.swift's `mutate()`; kept next to `beginMutation`.
    func finishMutation(generation: Int, failure: Error?) {
        guard self.generation == generation else { return }
        if let failure {
            mutationFailures += 1
            lastError = Self.describe(failure)
            // Protected from the reloads this mutation set off — its own, and the
            // watcher-driven one that git's writes inside `.git` trigger in parallel.
            errorIsSticky = true
            // A refusal a stash answers: the banner and its Stash and Continue go up together,
            // for this generation only (a stale one returned above).
            if let offered = failure as? RefusalWithStashOffer {
                stashAndContinueOffer = offered.offer
                stashAndContinueBanner = lastError
                dismissStalePullOffer(in: snapshot)
            }
            // A refusal that means "look again": the banner and its Ask Again, the same way.
            if let refused = failure as? HistoryActionRefused, let retry = refused.retry {
                askAgainOffer = retry
                askAgainBanner = lastError
            }
        } else if lastError == RemoteWording.mutationBusy
            || (isApplyingClipboardPatch && lastError == ClipboardPatchWording.openWhileApplying)
        {
            // A refusal that said a change was running, put up while this one ran (every gated
            // request shares the sentence): the change has ended, so the sentence is no longer true.
            lastError = nil
            errorIsSticky = false
        }
        isMutating = false
        if resolverReconcilePending {
            resolverReconcilePending = false
            reconcileResolverDrafts(afterGitterWrite: true)
        }
        isApplyingClipboardPatch = false
    }

    // MARK: - Network lane bookkeeping

    /// The lane's activity when it is one that stops the user: everything except the automatic
    /// fetch. An automatic fetch never makes the user wait — Fetch, Pull, Push and the sheets'
    /// buttons stay available, and starting any of them stops it (`beginRemote`) — so the
    /// blocked reasons read this rather than `remoteActivity`.
    var blockingRemoteActivity: RemoteActivity? {
        remoteActivity?.kind == .autoFetch ? nil : remoteActivity
    }

    /// Whether `lane` is still the one on the lane: not freed, not replaced (a user's action
    /// pre-empting an automatic fetch), not left behind by `open()`.
    // internal (not private): used by +Remotes.swift's automatic fetch
    func isCurrentLane(_ lane: RemoteLane) -> Bool {
        lane.token == laneToken && generation == lane.generation && remoteActivity != nil
    }

    // internal (not private(set) write): used by +Remotes.swift's `runOnLane`, once the lane's
    // banner, sheet or notice is up
    func noteLaneMessageToRead(_ text: String) {
        laneMessagesToRead += 1
        lastLaneMessageToRead = text
    }

    // internal (not private(set) write): used by +Remotes.swift's automatic fetch and its
    // manual fetch from every remote
    func setLastAutoFetchFailure(_ reason: String?) {
        lastAutoFetchFailure = reason
    }

    /// The user has decided to quit while the lane was busy (`QuitGuard`). Nothing new starts on
    /// the lane from here, and the automatic fetch's schedule stops. (The alert's "Don't Quit"
    /// never gets here.)
    func beginTerminating() {
        hostedReview?.cancelRead()
        isTerminating = true
        cancelCopyAllChanges()
        autoFetchScheduler.stop()
    }

    /// The quit was called off after all: "Wait" was chosen, and the write it waited for ended
    /// with a banner the user has to read. Everything is available again, the schedule too.
    func endTerminating() {
        guard isTerminating else { return }
        isTerminating = false
        resumeQuitFollowUpIfAllowed()
        if root != nil, !isClosed { autoFetchScheduler.start(for: self) }
    }

    private func resumeQuitFollowUpIfAllowed() {
        guard !isTerminating, !isLocalQuitPending, let held = followUpHeldForQuit else { return }
        followUpHeldForQuit = nil
        if !isClosed, held.generation == generation { held.run() }
    }

    /// A parked continuation belongs to the generation that authorized it.
    // internal (not private(set) write): used by +Remotes.swift's `runOnLane`
    func holdFollowUpForQuit(_ followUp: @escaping @MainActor () -> Void) {
        followUpHeldForQuit = (generation, followUp)
    }

    /// The banner `beginRemote` would show refusing this claim now, or nil — asked without
    /// claiming anything, so a sheet's Confirm can refuse while the sheet is still up. The same
    /// three refusals, in its order: quitting, the lane taken by anything but an automatic
    /// fetch (which a user's claim stops instead), the mutation slot held.
    // internal (not private): used by +Tags.swift's `confirmDeleteRemoteTag`
    func laneClaimRefusal(_ kind: RemoteActivity.Kind, holdingMutation: Bool) -> String? {
        if isLocalQuitPending { return LocalMutationWording.quitPending }
        return Self.laneClaimRefusal(
            kind, holdingMutation: holdingMutation, isTerminating: isTerminating,
            remoteActivity: remoteActivity, isMutating: isMutating)
    }

    static func laneClaimRefusal(
        _ kind: RemoteActivity.Kind, holdingMutation: Bool, isTerminating: Bool,
        remoteActivity: RemoteActivity?, isMutating: Bool
    ) -> String? {
        if isTerminating { return RemoteWording.refusedWhileQuitting }
        if let remoteActivity, !(remoteActivity.kind == .autoFetch && kind != .autoFetch) {
            return RemoteWording.laneBusy(remoteActivity)
        }
        if holdingMutation, isMutating { return RemoteWording.mutationBusy }
        return nil
    }

    /// Claims the network lane — and, for a write, the mutation slot as well — returning the
    /// ticket to hand back to `finishRemote`, or nil when it cannot be claimed. Busy lanes
    /// report their reason. During the local Quit fence the UI supplies the blocked reason
    /// and fresh claims return silently, preserving the tracked operation's banner.
    ///
    /// `quiet` is for the follow-up fetch after a cancelled or failed write: it must not clear
    /// the banner that says the remote may or may not have changed, which is the one thing the
    /// user has to read.
    ///
    /// **An automatic fetch gives way.** Anything else claiming the lane while one runs cancels
    /// it and takes the lane; the task that ran it is returned as `preempted`, and the caller
    /// waits for it before starting git, so two fetches never write the same refs at once (a
    /// cancelled git is gone within the runner's escalation). If the claim fails for another
    /// reason — the mutation slot is taken — the automatic fetch is left running.
    ///
    /// While quitting (`isTerminating`) nothing is claimed. The user's own action says why in
    /// the banner — a click that does nothing and says nothing reads as a broken button; the
    /// quiet ones (the automatic fetch, a write's follow-up fetch) say nothing. That banner is
    /// not a lane's ending, so it does not call a held quit off (`laneMessagesToRead`).
    // internal (not private): used by +Remotes.swift's `runOnLane`
    func beginRemote(
        _ kind: RemoteActivity.Kind, remote: String?, holdingMutation: Bool, quiet: Bool = false
    ) -> (lane: RemoteLane, preempted: Task<Void, Never>?)? {
        // A closed window's store claims nothing, and says nothing: nobody would see it.
        guard root != nil, !isClosed, !isLocalQuitPending || admittingLaneFollowUp else { return nil }
        guard !isTerminating else {
            if !quiet, kind != .autoFetch { showStickyError(RemoteWording.refusedWhileQuitting) }
            return nil
        }
        let preempting = remoteActivity?.kind == .autoFetch && kind != .autoFetch
        if let remoteActivity, !preempting {
            if !quiet { showStickyError(RemoteWording.laneBusy(remoteActivity)) }
            return nil
        }
        watcherEventDuringLane = false
        var mutationGeneration: Int?
        var localID: LocalMutationID?
        if holdingMutation {
            guard let claimed = beginMutation() else {
                showStickyError(RemoteWording.mutationBusy)
                return nil
            }
            mutationGeneration = claimed
            if let name = LocalQuitWording.housekeepingAction(kind) { localID = newLocalMutation(actionName: name) }
        } else if !quiet {
            // What `beginMutation` does for a mutation: a new attempt supersedes the last one's
            // message and notice.
            if errorIsSticky {
                lastError = nil
                errorIsSticky = false
            }
            dismissNotice()
        }
        var preempted: Task<Void, Never>?
        if preempting {
            preempted = remoteTask
            remoteTask?.cancel()
            remoteTask = nil
        }
        // "Force Push…" answers the refusal on screen; the automatic fetch is not something the
        // user did, and must not take that answer away every ten minutes. (The force push reads
        // its lease with a fetch of its own, so a tracking ref moved meanwhile changes nothing.)
        if kind != .autoFetch {
            rejectedPush = nil
            clearStashAndContinueOffer()
            clearAskAgainOffer()
        }
        // A pushed branch's link is about the push before this one; this one says its own.
        switch kind {
        case .push, .publish, .forcePush:
            if stickyNotice?.links.isEmpty == false { stickyNotice = nil }
        case .fetch, .autoFetch, .pull, .deleteRemoteBranch, .pushTag, .deleteRemoteTag, .prune,
            .fastForward, .renameRemote, .removeRemote:
            break
        }
        laneToken += 1
        remoteActivity = RemoteActivity(kind: kind, remote: remote, progress: nil)
        return (
            RemoteLane(
                token: laneToken, generation: generation, mutationGeneration: mutationGeneration, localID: localID),
            preempted
        )
    }

    /// Frees the lane `lane` holds. Does nothing for a lane `open()` has already reset or a
    /// later one replaced. The mutation slot, if the lane holds it, is released separately by
    /// `finishMutation`, after the banner is decided.
    // internal (not private): used by +Remotes.swift's `runOnLane`
    func finishRemote(_ lane: RemoteLane) {
        guard lane.token == laneToken, generation == lane.generation else { return }
        // A refusal made while this lane was busy ("Wait for the fetch to finish…") is about a
        // state that has just ended; left up, it would sit beside the fetch's own notice
        // telling the user to wait for something already done. The same for "wait before
        // opening another repository": the write it waited for is over, and opening is allowed.
        // And for the quit's "called off: still running after …" (`showQuitWaitGaveUp`): it is
        // still running no more.
        if let remoteActivity,
            lastError == RemoteWording.laneBusy(remoteActivity)
                || lastError == RemoteWording.openRefusedDuringWrite(remoteActivity)
                || (quitWaitGaveUpBanner != nil && lastError == quitWaitGaveUpBanner)
        {
            lastError = nil
            errorIsSticky = false
        }
        quitWaitGaveUpBanner = nil
        remoteActivity = nil
        remoteTask = nil
    }

    // internal (not private(set) write): used by +Refresh.swift's `scheduleRefresh` (true) and
    // +Remotes.swift's `laneRefresh` (false, as the lane's reload begins)
    func setWatcherEventDuringLane(_ value: Bool) {
        watcherEventDuringLane = value
    }

    /// Stores git's latest progress segment — **made plain first**: the progress stream is
    /// git's whole stderr, and that includes the server's own `remote:` lines, which can carry
    /// escape sequences and URLs with credentials in them. Done here, on the main-actor hop the
    /// relay already throttles to ten a second, so the pipe's queue stays as cheap as it was.
    /// A segment that is nothing once made plain leaves the previous one standing.
    // internal (not private): used by +Remotes.swift's progress relay
    func setRemoteProgress(_ text: String, lane: RemoteLane) {
        guard lane.token == laneToken, generation == lane.generation, remoteActivity != nil
        else { return }
        let shown = RemoteWording.plain(text)
        guard !shown.isEmpty else { return }
        remoteActivity?.progress = shown
    }

    /// A banner that the reloads it provokes must not erase, for work that does not go through
    /// `mutate` (a fetch holds only the lane) or for a refusal made before anything ran.
    // internal (not private): used by +Remotes.swift and +RemoteSheets.swift
    func showStickyError(_ message: String) {
        setError(message)
        errorIsSticky = true
        // Another banner: the refusal Stash and Continue (or Ask Again) answered is off the screen.
        clearStashAndContinueOffer()
        clearAskAgainOffer()
    }

    /// `QuitGuard`'s banner at Wait's bound (`RemoteWording.quitWaitGaveUp`), sticky, and noted so
    /// that the lane's end takes it down (`finishRemote`).
    func showQuitWaitGaveUp(_ message: String) {
        showStickyError(message)
        quitWaitGaveUpBanner = lastError
    }

    /// The offer, while the banner on screen is still the refusal it was made for — never
    /// beside some other message that happened to replace it (a failed reload, say, which
    /// writes `lastError` without going through any of the places that clear the offer).
    var offeredStashAndContinue: StashAndContinueOffer? {
        guard let offer = stashAndContinueOffer, let lastError, lastError == stashAndContinueBanner
        else { return nil }
        return offer
    }

    private func dismissStalePullOffer(in latest: RepoSnapshot?) {
        guard let latest, case .confirmedPull(let review, _) = offeredStashAndContinue?.action,
            let mismatch = review.mismatch(in: latest) else { return }
        showStickyError(RemoteWording.pullReviewFailure(mismatch))
    }

    // internal (not private(set) write): used by +Errors.swift's `dismissError()`
    func clearStashAndContinueOffer() {
        stashAndContinueOffer = nil
        stashAndContinueBanner = nil
    }

    /// Ask Again's action, while the banner on screen is still the refusal it was made for — as
    /// `offeredStashAndContinue` checks its own.
    var offeredAskAgain: PendingBranchAction? {
        guard let offer = askAgainOffer, let lastError, lastError == askAgainBanner else { return nil }
        return offer
    }

    // internal (not private(set) write): used by +Errors.swift's `dismissError()`
    func clearAskAgainOffer() {
        askAgainOffer = nil
        askAgainBanner = nil
    }

    // internal (not private(set) write): used by +Tags.swift, once a remote has answered
    func noteRemoteTag(_ name: String, on remote: String, id: String?) {
        remoteTagsSeen.note(name, on: remote, id: id)
    }

    /// Keeps `receipt` and puts up the deleted-tags notice naming every tag still deleted —
    /// over whatever sticky notice was there, as any new sticky notice does.
    /// internal (not private(set) write): used by +Tags.swift's `confirmDeleteTag`
    func recordTagDeleted(_ receipt: TagReceipt) {
        deletedTags.add(receipt)
        let notice = TagWording.deletedNotice(deletedTags.receipts)
        stickyNotice = notice
        deletedTagsNotice = notice
    }

    /// Ends these receipts: their tags were restored (or are back).
    /// internal (not private(set) write): used by +Tags.swift's `finishTagRestore`
    func forgetDeletedTags(_ receipts: [TagReceipt]) {
        deletedTags.remove(receipts)
        refreshDeletedTagsNotice()
    }

    /// The deleted-tags notice, rebuilt for the receipts left — or taken down with the last —
    /// while it is still the one on screen. Replaced or dismissed, it stays gone: the rows
    /// under Tags still offer every receipt.
    private func refreshDeletedTagsNotice() {
        guard let shown = deletedTagsNotice else { return }
        guard stickyNotice == shown else {
            deletedTagsNotice = nil
            return
        }
        let next = deletedTags.receipts.isEmpty ? nil : TagWording.deletedNotice(deletedTags.receipts)
        stickyNotice = next
        deletedTagsNotice = next
    }

    // internal (not private(set) write): used by +Remotes.swift, right after the banner it
    // belongs to has been put up
    func setRejectedPush(_ value: RejectedPush?) {
        rejectedPush = value.map {
            RejectedPush(branch: $0.branch, remote: $0.remote, remoteRef: $0.remoteRef,
                rejection: $0.rejection, banner: DiagnosticRedaction.prose($0.banner))
        }
    }

    /// The one place the resolver's document is written.
    /// internal (not private): used by +Conflicts.swift's `loadConflict()`
    func setConflict(_ document: ConflictDocument?, progress: OperationProgress?) {
        conflictDocument = document
        conflictProgress = progress
    }

    /// internal (not private(set) write): used by +Conflicts.swift's `loadConflict()`
    func setConflictLoadFailure(_ failure: ConflictLoadFailure?) {
        conflictLoadFailure = failure
    }

    /// internal (not private(set) write): used by +Conflicts.swift's `loadConflict()`
    func setResolverWholeFileSides(_ sides: ResolverWholeFileSides?) {
        resolverWholeFileSides = sides
    }

    /// internal (not private(set) write): used by +Conflicts.swift's `loadConflict()`
    func setReopenablePath(_ path: String?) {
        reopenablePath = path
    }

    /// internal (not private(set) write): used by +Resolver.swift
    func setResolverFocus(_ focus: ResolverFocus?) {
        resolverFocus = focus
    }

    /// One file's draft, or (nil) none. internal (not private(set) write): used by
    /// +Resolver.swift and +Conflicts.swift's `loadConflict()`
    func setResolverDraft(_ path: String, _ draft: ResolverDraft?) {
        resolverDrafts[path] = draft
    }

    /// internal (not private(set) write): used by +Resolver.swift
    func setResolverDrafts(_ drafts: [String: ResolverDraft]) {
        resolverDrafts = drafts
    }

    /// internal (not private(set) write): used by +Resolver.swift
    func setResolvedThisSession(_ paths: [String]) {
        resolvedThisSession = paths
    }

    /// internal (not private(set) write): used by +Resolver.swift
    func setResolverOperation(_ operation: RepositoryOperation?) {
        resolverOperation = operation
    }

    /// internal (not private(set) write): used by +Resolver.swift
    func setResolverEndedOperation(_ operation: RepositoryOperation?) {
        resolverEndedOperation = operation
    }

    /// internal (not private(set) write): used by +Resolver.swift
    func setResolverLandsOnLast(_ value: Bool) {
        resolverLandsOnLast = value
    }

    /// internal (not private(set) write): used by +Resolver.swift's `refreshResolverSummaries`
    func setResolverSummaries(_ summaries: [String: ResolverSummary]) {
        resolverSummaries = summaries
    }

    /// internal (not private(set) write): used by +Resolver.swift's `refreshResolverSummaries`
    func setResolverSummariesReading(_ files: [ConflictedFile]) {
        resolverSummariesReading = files
    }

    /// internal (not private(set) write): used by +Resolver.swift's `reconcileResolverDrafts`
    func setResolverReconcilePending(_ value: Bool) {
        resolverReconcilePending = value
    }

    /// internal (not private(set) write): used by +Refresh.swift's `loadSnapshot()`, right after
    /// `setSnapshot`, with the stop read for that snapshot.
    func setOperationStop(_ stop: OperationStop?, halted: HaltedSequence?) {
        operationStop = stop
        haltedSequence = halted
    }

    /// Prefills the composer for the stop on screen (`ComposerPrefill.apply`). `restart` forgets
    /// which stop it last filled for: after a Continue the draft was used and reset, and the stop
    /// it stopped at again must fill it, although the reload before saw that stop already.
    /// internal (not private(set) write): used by +Refresh.swift and +Continue.swift
    func syncDraftWithOperation(restart: Bool = false) {
        if restart { prefilledStopKey = nil }
        prefilledStopKey = ComposerPrefill.apply(operationStop, lastKey: prefilledStopKey, to: draft)
    }

    /// The one place `diff` is written, so `diffIsStaged` can never drift from it.
    /// internal (not private): used by +Detail.swift's `loadDiff()`; kept here since it writes
    /// `diff`/`diffIsStaged` and both stay `private(set)`.
    func setDiff(_ newDiff: [FileDiff], staged: Bool, allowsClipboardCopy: Bool = true) {
        // A file diff equal to one on screen (its lines, ids and blob ids, so its sources too)
        // keeps its colours, so a reload of the same diff never blinks plain (Ruling 7). Any
        // other entry goes: a changed file's line ids now name other lines.
        let kept = diffSyntax.filter { id, _ in
            guard let new = newDiff.first(where: { $0.id == id }) else { return false }
            return new == diff.first { $0.id == id }
        }
        diff = newDiff
        diffIsStaged = staged
        displayedDiffAllowsClipboardCopy = allowsClipboardCopy
        diffSyntaxTask?.cancel()
        if kept.count != diffSyntax.count { diffSyntax = kept }
    }

    /// internal (not private(set) write): used by +DiffSyntax.swift's `loadDiffSyntax`, for the
    /// diff on screen only.
    func setDiffSyntax(_ colours: [FileDiff.ID: [DiffLine.ID: [SyntaxToken]]]) {
        diffSyntax.merge(colours) { _, new in new }
    }
}
