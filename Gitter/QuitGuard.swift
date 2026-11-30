import AppKit

/// What quitting does while a network lane is busy — over every store a quit takes with it
/// (`AppModel.quitStores()`, every registered store; E2 Tasks 2 and 3): the lanes decide together (`decision`), and the reply
/// waits until every lane is free. The sheets are already closed: `QuitFlow`, the one way in,
/// closes them before it terminates, since AppKit never asks the delegate while one is attached.
///
/// Without this, ⌘Q left git running: it runs in a process group of its own, nothing cancelled
/// `remoteTask`, and git — re-parented to pid 1 — finished on its own, so a push whose pack was
/// already out could land on the server after Gitter was gone, with no message anywhere
/// (measured in Tasks 8 and 9). So `applicationShouldTerminate` answers `.terminateLater`
/// whenever the lane is busy, and replies once it has freed:
///
/// | on the lane | what quitting does |
/// |---|---|
/// | nothing | quits at once — once the drafts question below, if any, is answered |
/// | fetch, automatic fetch, pull (its fetch) | stops it and quits when the lane frees — at most `readStopBound` (the runner's escalation ends git within about two grace periods) |
/// | push, publish, force push, delete on a remote | asks: **Wait** (default) lets it finish — stopping every read on any lane — then quits, unless a lane that had a write has ended since the quit was asked with a banner, a sheet or a notice with a warning in it, which is then left on screen and the quit called off; and unless it is still running after `waitBound`, when the quit is called off with a banner saying so; **Stop and Quit** stops it and quits when the lane frees; **Don't Quit** calls the quit off |
///
/// A write running when Quit is requested keeps its receipt by store and lane token. The write
/// may finish under a question and hand its lane to a verification fetch. Draft decisions and
/// Don't Quit preserve the result, and Wait checks it before stopping reads and as work finishes.
///
/// Once the user has decided to quit (every row but "Don't Quit"), `beginTerminating()` stops
/// anything new from starting on the lane — the automatic fetch, a pull's merge, a cancelled
/// write's follow-up fetch — so the lane can only free; a Fetch, Pull or Push the user asks for
/// meanwhile is refused with a sentence saying so. Stop (⌘.) still works while the quit is held.
///
/// A second quit (⌘Q again) while one is held does nothing: `QuitFlow` ignores a request while a
/// quit is under way, and AppKit does not ask `applicationShouldTerminate` again until the first
/// is answered. Every answer of false ends the quit for `QuitFlow` (`quitEnded`). Every ending
/// answers the quit Apple Events held meanwhile (`wentAhead`, `calledOff`): 0, or −128.
///
/// A window closed while its store writes is hidden, not closed (E3 Task 5): the question fronts it
/// (`frontWindowToAsk`), and a hidden store's failure under Wait is told by its own hidden ending's
/// alert. The receipt's message count prevents a second alert if the original alert already
/// reported the result before the window closed.
///
/// **Drafts first** (Task 7): before any of this, drafts with changes in any window are asked
/// about once, counted across every window (`changedDraftCount`): Cancel calls the quit off,
/// Discard and Quit lets the lanes decide as in the table, on the same held reply and against
/// the lanes as they were at the quit. Discard and Quit leaves the drafts in their windows until
/// termination actually proceeds.
///
/// **Not covered:** a SIGTERM (`kill`, a logout that force-quits) never reaches
/// `applicationShouldTerminate`, and git is left running as before. A confirmed clipboard apply specifically
/// calls off quitting until the result reaches its repository window.
@MainActor
enum QuitGuard {
    /// How long a stopped fetch may take to go before the app quits anyway. The runner ends a
    /// cancelled git within about two grace periods (2 s each); this is generous on top.
    static let readStopBound: Duration = .seconds(10)

    /// How long **Wait** waits for a write before it gives up on quitting (final review's fix
    /// wave). It used to wait without end: a push stuck on a server that never answers held the
    /// quit — and the app, with every new lane claim refused — for as long as git ran, with
    /// nothing on screen to say why nothing happened. Ten minutes is far past any push the lane
    /// makes while leaving a stuck one visibly stuck; at the bound the quit is **called off**,
    /// never turned into a quit: the write is still running, and quitting now is the silent
    /// loss this type exists to prevent. The banner says so and the user chooses again.
    ///
    /// DEBUG builds read `GITTER_DEBUG_QUIT_WAIT=<seconds>` so the harness can reach the bound.
    static var waitBound: Duration {
        #if DEBUG
            if let seconds = ProcessInfo.processInfo.environment["GITTER_DEBUG_QUIT_WAIT"]
                .flatMap(Double.init), seconds > 0
            {
                return .milliseconds(Int(seconds * 1000))
            }
        #endif
        return .seconds(600)
    }

    /// What happens when a bound passes with the lane still busy.
    private enum AtTheBound {
        /// A stopped read: git has been told to go and the runner's escalation ends it; quit.
        case quitAnyway
        /// A write the user chose to wait for: still running, so the quit is called off.
        case callOff
    }

    /// What quitting does about every store's lane, from the lanes alone (`[]` and all-free
    /// alike quit now). A write anywhere is asked about — the first one, by its index into the
    /// stores — whatever reads run beside it; otherwise any read is stopped.
    enum Decision: Equatable {
        case now
        case stopReads
        case ask(writeAt: Int)
    }

    static func decision(_ lanes: [RemoteActivity?]) -> Decision {
        if let write = lanes.firstIndex(where: { $0?.isWrite == true }) { return .ask(writeAt: write) }
        return lanes.contains { $0 != nil } ? .stopReads : .now
    }

    /// What the quit puts on screen and how it answers AppKit: the live ones in the app; a test
    /// records the questions and the replies instead (Task 7), so no alert is raised and no
    /// reply of true ever reaches the test host.
    struct Environment {
        /// Raises `alert` — as a sheet on `window` (or on the sheet it already has), or app-modal
        /// for nil, from the run loop so that every other window's work goes on under it (C3) —
        /// and hands `answer` the button pressed.
        var present: @MainActor (_ alert: NSAlert, _ window: NSWindow?,
            _ answer: @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void
        /// The reply to a `.terminateLater`.
        var reply: @MainActor (Bool) -> Void

        static let live = Environment(
            present: { alert, window, answer in
                if let window {
                    alert.beginSheetModal(for: window.attachedSheet ?? window, completionHandler: answer)
                } else {
                    ModalAlert.raise(alert, then: answer)
                }
            },
            reply: { NSApp.reply(toApplicationShouldTerminate: $0) })
    }

    static var environment = Environment.live

    /// How many conflicted files have drafts with changes across `stores` — read-only ones too,
    /// which quitting loses as well — counting only stores whose window is still open (a closed
    /// window asked before it closed, Task 7).
    static func changedDraftCount(_ stores: [RepositoryStore]) -> Int {
        stores.filter { !$0.isClosed }.reduce(0) { $0 + $1.changedDraftPaths.count }
    }

    /// Message-count baseline for guard callers without the token-specific `LocalQuitRequest`.
    struct AskedLanes: Equatable {
        /// Per store, whether its lane ran a write.
        let writes: [Bool]
        /// Per store, `laneMessagesToRead`.
        let messages: [Int]

        @MainActor init(_ stores: [RepositoryStore]) {
            writes = stores.map { $0.remoteActivity?.isWrite == true }
            messages = stores.map(\.laneMessagesToRead)
        }

        /// What the call-off compares: the count for a store that had a write, nil for every other.
        var countsForWrites: [Int?] { zip(writes, messages).map { $0 ? $1 : nil } }
    }

    private static var storesInDraftQuit: Set<ObjectIdentifier> = []

    static func retainsDrafts(of store: RepositoryStore) -> Bool {
        storesInDraftQuit.contains(ObjectIdentifier(store)) && !store.changedDraftPaths.isEmpty
    }

    /// The answer to `applicationShouldTerminate`, over every store a quit takes with it
    /// (`AppModel.quitStores()`). Every path that answers false tells `QuitFlow` the quit has
    /// ended (`quitEnded`) and ends the terminating of every store it began.
    ///
    /// Drafts with changes in any window are asked about first, once, counted across every window
    /// (Task 7): `.terminateLater`, and the reply waits on the answer — a logout waits on it as on
    /// an unsaved document. Cancel calls the quit off; Discard and Quit goes on to the lanes as
    /// below, on the same held reply, against the lanes as they were when the quit was asked; the
    /// drafts are dropped by nothing but the quit itself.
    static func shouldTerminate(
        _ stores: [RepositoryStore], request: LocalQuitRequest? = nil
    ) -> NSApplication.TerminateReply {
        if refuseWhileApplyingClipboardPatch(stores) || refuseWhileWritingHostedReview(stores)
            || refuseWhileEditingHostedDraft(stores) || refuseWhileEditingHostedSummary(stores) {
            return .terminateCancel
        }
        let asked = AskedLanes(stores)
        let drafts = changedDraftCount(stores)
        guard drafts == 0 else {
            log("quit: \(drafts) conflicted file(s) with changes, asking")
            storesInDraftQuit = Set(stores.map(ObjectIdentifier.init))
            askAboutDrafts(drafts, stores: stores, asked: asked, request: request)
            return .terminateLater
        }
        return decideLanes(stores, askedAtQuit: nil, request: request)
    }

    /// The lanes' part of the quit (the table above). `askedAtQuit`: the reply is already
    /// `.terminateLater` — after the drafts question — so quitting now is a reply of true too,
    /// and the original write can call Quit off with its captured receipt. The snapshot supplies
    /// the earlier lane counts when the caller has no request.
    @discardableResult
    private static func decideLanes(
        _ stores: [RepositoryStore], askedAtQuit: AskedLanes?, request: LocalQuitRequest?
    ) -> NSApplication.TerminateReply {
        let replyPending = askedAtQuit != nil
        if refuseWhileApplyingClipboardPatch(stores, replyPending: replyPending)
            || refuseWhileWritingHostedReview(stores, replyPending: replyPending)
            || refuseWhileEditingHostedDraft(stores, replyPending: replyPending)
            || refuseWhileEditingHostedSummary(stores, replyPending: replyPending) { return .terminateCancel }
        if replyPending, refuseForCompletedWrites(request, replyPending: true) { return .terminateCancel }
        if request == nil, let askedAtQuit,
            let calling = callingOff(
                stores, before: askedAtQuit.countsForWrites, hasWindow: { hasWindow($0, in: AppModel.windows) })
        {
            log(
                "quit: called off, a write running at the quit ended with something to read: "
                    + (calling.store.lastLaneMessageToRead ?? "?"))
            callOff()
            if let text = calling.windowlessAlert { tell(text) }
            return .terminateCancel
        }
        let lanes = stores.map(\.remoteActivity)
        switch decision(lanes) {
        case .now:
            log("quit: the lane is free, quitting now")
            if askedAtQuit != nil {
                quit()
            } else {
                // No reply to AppKit: `.terminateNow` is the answer.
                wentAhead(reply: { _ in })
            }
            return .terminateNow
        case .stopReads:
            let kinds = lanes.compactMap { $0.map { "\($0.kind)" } }
            log("quit: stopping \(kinds.joined(separator: ", ")) and quitting when the lane frees")
            for store in stores {
                store.beginTerminating()
                store.cancelRemoteActivity()
            }
            replyWhenLanesFree(
                stores, bound: readStopBound, atTheBound: .quitAnyway, callOffIfToldSince: nil)
            return .terminateLater
        case .ask(let index):
            guard let activity = lanes[index] else { preconditionFailure("asked about a free lane") }
            log("quit: \(activity.kind) is a write, asking")
            let now = AskedLanes(stores)
            // Before the alert — or, after the drafts question, at the quit: whatever any lane ends
            // with from then on is unread.
            let writes = askedAtQuit.map { zip($0.writes, now.writes).map { $0 || $1 } } ?? now.writes
            ask(
                about: activity, of: stores[index], stores: stores, writesAsked: writes,
                messagesBefore: (askedAtQuit ?? now).messages, request: request)
            return .terminateLater
        }
    }

    /// Refuse before dismissing sheets or proceeding past a held quit reply. An apply still
    /// preparing, writing, or refreshing must have a window for its final outcome.
    static func refuseWhileApplyingClipboardPatch(_ stores: [RepositoryStore], replyPending: Bool = false) -> Bool {
        guard stores.contains(where: \.isApplyingClipboardPatch) else { return false }
        log("quit: called off while applying a clipboard patch")
        if replyPending {
            callOff()
        } else {
            calledOff(reply: { _ in })
        }
        tell(ClipboardPatchWording.quitWhileApplying)
        return true
    }

    static func refuseWhileWritingHostedReview(_ stores: [RepositoryStore], replyPending: Bool = false) -> Bool {
        guard let writing = stores.first(where: \.isHostedReviewWriting) else { return false }
        if replyPending {
            callOff()
        } else {
            calledOff(reply: { _ in })
        }
        writing.refuseHostedReviewInterruption()
        writing.registry?.show(writing)
        return true
    }

    static func refuseWhileEditingHostedDraft(_ stores: [RepositoryStore], replyPending: Bool = false) -> Bool {
        guard let editing = stores.first(where: { $0.hostedReview?.hasOpenEditor == true }) else { return false }
        log("quit: called off while a hosted review editor is open")
        if replyPending {
            callOff()
        } else {
            calledOff(reply: { _ in })
        }
        editing.registry?.show(editing)
        let message = editing.hostedReview?.threadReply == nil
            ? HostedReviewWording.quitWhileEditingDraft : HostedReviewWording.quitWhileEditingReply
        tell(message, window: editing.registry?.window(of: editing))
        return true
    }

    static func refuseWhileEditingHostedSummary(_ stores: [RepositoryStore], replyPending: Bool = false) -> Bool {
        guard let editing = stores.first(where: { $0.hostedReview?.hasUnsettledSummary == true }) else { return false }
        log("quit: called off while a hosted review summary has unsaved changes")
        if replyPending {
            callOff()
        } else {
            calledOff(reply: { _ in })
        }
        editing.registry?.show(editing)
        tell(HostedReviewWording.quitWhileEditingSummary, window: editing.registry?.window(of: editing))
        return true
    }

    /// The drafts question (`ConflictWording.closeQuestion`, Cancel / Discard and Quit): on the
    /// window of the first store with changed drafts when it is on screen, app-modal otherwise.
    /// Answered in its completion, synchronously — while the quit is held no `Task` may run.
    private static func askAboutDrafts(
        _ count: Int, stores: [RepositoryStore], asked: AskedLanes, request: LocalQuitRequest?
    ) {
        let alert = HiddenWindowEnvironment.makeCloseQuestion(count, discard: ConflictWording.discardAndQuit)
        let window = stores.first { !$0.isClosed && !$0.changedDraftPaths.isEmpty }
            .flatMap { AppModel.windows.window(of: $0) }
            .flatMap { $0.isVisible ? $0 : nil }
        let eventLog = stores.first?.eventLog ?? .none
        environment.present(alert, window) { response in
            let discard = response == .alertSecondButtonReturn
            eventLog.write(
                "quit drafts question: \(discard ? ConflictWording.discardAndQuit : ConflictWording.cancel)")
            guard discard else {
                log("quit: Cancel, the drafts are kept")
                callOff(reportingWritesFrom: request)
                return
            }
            log("quit: Discard and Quit")
            decideLanes(stores, askedAtQuit: asked, request: request)
        }
    }

    /// The quit question's three answers, in the order of its buttons.
    enum Answer: Equatable {
        case wait, stopAndQuit, dontQuit

        var title: String {
            switch self {
            case .wait: RemoteWording.quitWait
            case .stopAndQuit: RemoteWording.quitStop
            case .dontQuit: RemoteWording.quitCancel
            }
        }
    }

    /// The question's `response`, read once — the first button Wait, the second Stop and Quit,
    /// anything else (the third, Escape) Don't Quit — and told to `eventLog` as
    /// `quit question: <button>` (internal for tests).
    static func answer(_ response: NSApplication.ModalResponse, toldTo eventLog: EventLog) -> Answer {
        let answer: Answer =
            switch response {
            case .alertFirstButtonReturn: .wait
            case .alertSecondButtonReturn: .stopAndQuit
            default: .dontQuit
            }
        eventLog.write("quit question: \(answer.title)")
        return answer
    }

    private static func ask(
        about activity: RemoteActivity, of writing: RepositoryStore, stores: [RepositoryStore],
        writesAsked: [Bool], messagesBefore: [Int], request: LocalQuitRequest?
    ) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = RemoteWording.quitDuringWriteTitle(activity)
        alert.informativeText = RemoteWording.quitDuringWriteMessage
        // First button: the default, Return. The safe answer.
        alert.addButton(withTitle: RemoteWording.quitWait)
        let stop = alert.addButton(withTitle: RemoteWording.quitStop)
        stop.hasDestructiveAction = true
        let cancel = alert.addButton(withTitle: RemoteWording.quitCancel)
        cancel.keyEquivalent = "\u{1b}"

        let eventLog = writing.eventLog
        let answer: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            switch Self.answer(response, toldTo: eventLog) {
            case .wait:
                log("quit: Wait")
                if refuseForCompletedWrites(request, replyPending: true) { return }
                let compared = beginWaiting(stores, writesAsked: writesAsked, messagesBefore: messagesBefore)
                replyWhenLanesFree(
                    stores, bound: waitBound, atTheBound: .callOff,
                    callOffIfToldSince: request == nil ? compared : nil, request: request)
            case .stopAndQuit:
                log("quit: Stop and Quit")
                for store in stores {
                    store.beginTerminating()
                    store.cancelRemoteActivity()
                }
                replyWhenLanesFree(
                    stores, bound: readStopBound, atTheBound: .quitAnyway,
                    callOffIfToldSince: nil)
            case .dontQuit:
                log("quit: Don't Quit")
                callOff(reportingWritesFrom: request)
            }
        }
        // As a sheet on the window showing the store with the write (or on the sheet it already
        // has), like every other question Gitter asks — a hidden one brought to the front first;
        // app-modal when there is no such window, or it is not on screen (minimized), raised from
        // the run loop so that every other window's work goes on under it (C3).
        environment.present(alert, frontWindowToAsk(about: writing, in: AppModel.windows), answer)
    }

    /// The window the quit's question about `writing`'s write goes on as a sheet, or nil for an
    /// app-modal question: its window if on screen; a hidden one (E3 Task 5, closed by the user
    /// while it wrote) **brought to the front first** (`WindowRegistry.show`, which makes it key,
    /// clears `isHidden`, stops its ending's watcher and puts its repository back on the open
    /// list), so the question has a window — a hidden window is never restored, so the quit must
    /// not go unseen there (C4); nil for no window (a closed one whose write still runs) or one not
    /// on screen otherwise. Not a lookup: named for what it does (final review M4).
    static func frontWindowToAsk(about writing: RepositoryStore, in registry: WindowRegistry) -> NSWindow? {
        guard let window = registry.window(of: writing) else { return nil }
        if writing.isHidden {
            registry.show(writing)
            return window
        }
        return window.isVisible ? window : nil
    }

    /// Replies to the pending terminate once every lane is free — or, once `bound` has passed with
    /// a lane still busy, as `atTheBound` says.
    ///
    /// Wait checks the original write receipts, even when a verification fetch has taken the lane.
    /// `callOffIfToldSince` compares message counts for a caller without a quit request.
    private static func replyWhenLanesFree(
        _ stores: [RepositoryStore], bound: Duration, atTheBound: AtTheBound,
        callOffIfToldSince before: [Int?]?, request: LocalQuitRequest? = nil
    ) {
        // Polled from a run-loop timer in the common modes, not from a Task: while the quit is
        // held AppKit spins the run loop in its modal-panel mode, and a timer there fires even if
        // the terminate came from inside a main-queue block — where no MainActor job can run, so
        // a Task would never get to look (and neither would the lane's own task, so the bound is
        // then what quits).
        let started = ContinuousClock.now
        let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
            let finish = MainActor.assumeIsolated { () -> (@MainActor @Sendable () -> Void)? in
                let waited = ContinuousClock.now - started
                if let refuse = completedWriteRefusal(request, replyPending: true) {
                    return {
                        for store in stores { store.endTerminating() }
                        refuse()
                    }
                }
                if let before,
                    let calling = callingOff(stores, before: before, hasWindow: { hasWindow($0, in: AppModel.windows) })
                {
                    return {
                        log(
                            "quit: called off, the lane ended with something to read: "
                                + (calling.store.lastLaneMessageToRead ?? "?"))
                        for store in stores { store.endTerminating() }
                        callOff()
                        if let text = calling.windowlessAlert { tell(text) }
                    }
                }
                guard stores.contains(where: { $0.remoteActivity != nil }) else {
                    return {
                        log("quit: the lane is free after \(waited), quitting")
                        quit()
                    }
                }
                guard waited > bound else { return nil }
                switch atTheBound {
                case .quitAnyway:
                    return {
                        log("quit: the lane did not free within \(bound); quitting anyway")
                        quit()
                    }
                case .callOff:
                    return {
                        log("quit: the lane did not free within \(bound); calling the quit off")
                        gaveUpWaiting(stores, after: bound)
                        callOff()
                    }
                }
            }
            guard let finish else { return }
            timer.invalidate()
            MainActor.assumeIsolated { finish() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Wait's bound has passed with a lane still busy (internal for tests): every store ends its
    /// terminating, and each one still busy says in its banner that the quit was called off for it
    /// (`RemoteWording.quitWaitGaveUp`) — a banner about the wait, which its lane's end takes down
    /// (`RepositoryStore.finishRemote`). The quit itself is called off by the caller.
    static func gaveUpWaiting(_ stores: [RepositoryStore], after bound: Duration) {
        // Read first: ending the terminating may start a follow-up that was held for the quit.
        let busy = stores.compactMap { store in store.remoteActivity.map { (store, $0) } }
        for store in stores { store.endTerminating() }
        for (store, activity) in busy {
            store.showQuitWaitGaveUp(RemoteWording.quitWaitGaveUp(activity, after: bound))
        }
    }

    /// **Wait** was chosen (Ruling 8): every store begins terminating, and every read running on
    /// any lane is stopped — the spec's "every running read is cancelled"; only the write the user
    /// chose to wait for is let run. Returns what the call-off compares, per store: the count of
    /// lane messages as it was when the quit was asked for a store that had a write then (or has one
    /// now), and nil for every other — a read's failure in another window calls off no quit.
    static func beginWaiting(
        _ stores: [RepositoryStore], writesAsked: [Bool], messagesBefore: [Int]
    ) -> [Int?] {
        zip(stores, zip(writesAsked, messagesBefore)).map { store, asked in
            let (hadWrite, count) = asked
            store.beginTerminating()
            let writing = store.remoteActivity?.isWrite == true
            if store.remoteActivity != nil, !writing { store.cancelRemoteActivity() }
            return hadWrite || writing ? count : nil
        }
    }

    /// The store whose lane has ended, since the quit was asked, with something the user has to
    /// read (`laneMessagesToRead` moved past its count in `before`), and is free: its message is
    /// left on screen and the quit called off. Only the stores with a count are looked at.
    static func storeCallingOff(_ stores: [RepositoryStore], before: [Int?]) -> RepositoryStore? {
        zip(stores, before).first { store, count in
            guard let count else { return false }
            return store.remoteActivity == nil && store.laneMessagesToRead != count
        }?.0
    }

    /// A held quit called off by a store's lane: which store, and — when that store has no window,
    /// its window having closed while its write ran — the alert that says what its banner would
    /// have said, so that no quit is called off silently (Ruling 10). Nil while no store calls it
    /// off (`storeCallingOff`).
    ///
    /// **A hidden window's store has a window** (`hasWindow`: `window(of:) != nil`, and a hidden
    /// store keeps its window, E3 Task 5): its call-off brings no alert of its own, because the
    /// store's own hidden ending already raises one — `WindowRegistry.hide` watches its work and,
    /// when the work ends with something to read, says it in `HiddenEnding`'s alert with Show and
    /// Close, whether a quit is held or not. That alert may be answered Close before the quit's
    /// Wait, closing the window for real: the store then has no window, but what its alert told is
    /// marked (`laneMessagesTold`), and `hasWindow` counts it as told. So a failure under a held
    /// quit is told exactly once, on every ordering: by this call-off for a store whose window
    /// really closed while it wrote with nothing told (E2's windowless store), by the hidden
    /// ending's alert for a hidden one. The quit is called off either way, as Wait says. (A store
    /// fronted to be asked about is no longer hidden; its banner is on screen.)
    struct CallOff {
        let store: RepositoryStore
        let windowlessAlert: String?
    }

    /// What the held quit's poll hands `callingOff` as `hasWindow` (internal for tests): whether
    /// `store`'s lane ending is told without the call-off's own alert — its window is there (on
    /// screen, or hidden: the hidden ending's alert tells it), or that alert has already told it
    /// and its Close then closed the window for real (fix round 1, Important 1).
    static func hasWindow(_ store: RepositoryStore, in registry: WindowRegistry) -> Bool {
        registry.window(of: store) != nil || store.laneMessagesTold == store.laneMessagesToRead
    }

    static func refuseForCompletedWrites(_ request: LocalQuitRequest?, replyPending: Bool = false) -> Bool {
        guard let refuse = completedWriteRefusal(request, replyPending: replyPending) else { return false }
        refuse()
        return true
    }

    private static func completedWriteRefusal(
        _ request: LocalQuitRequest?, replyPending: Bool
    ) -> (@MainActor @Sendable () -> Void)? {
        guard let request else { return nil }
        let writes = request.writesNeedingAttention
        guard !writes.isEmpty else { return nil }
        return {
            log("quit: called off, a remote write ended with something to read")
            // Releasing the quit can resume verification and change which results stay visible.
            calledOff(reply: replyPending ? replyToAppKit : { _ in })
            let messages = writes.compactMap { write -> String? in
                let store = write.store
                guard store.laneMessagesTold != write.messageCount else { return nil }
                let repository = store.root?.lastPathComponent
                let registry = store.registry ?? request.environment.registry ?? AppModel.windows
                guard registry.window(of: store) != nil else {
                    return RemoteWording.quitCalledOffInClosedWindow(repository: repository, told: write.detail)
                }
                guard !store.isHidden, !showsWriteResult(write.detail, in: store) else { return nil }
                return RemoteWording.repositoryResult(write.detail, repository: repository)
            }
            if !messages.isEmpty { tell(messages.joined(separator: "\n\n")) }
        }
    }

    private static func showsWriteResult(_ detail: String, in store: RepositoryStore) -> Bool {
        // A quiet follow-up fetch can still replace the write's error on its snapshot read.
        let banner = store.remoteActivity?.kind == .fetch ? nil : store.stickyError
        // MainWindow hides notices while Hosted Review is open. The transient slot can fade.
        let notice = store.hostedReview == nil ? store.stickyNotice?.text : nil
        if detail == banner || detail == notice { return true }
        // A write notice and its verification error can occupy separate durable slots.
        guard let notice, let banner else { return false }
        return detail == notice + "\n" + banner
    }

    static func callingOff(
        _ stores: [RepositoryStore], before: [Int?], hasWindow: (RepositoryStore) -> Bool
    ) -> CallOff? {
        guard let store = storeCallingOff(stores, before: before) else { return nil }
        guard !hasWindow(store) else { return CallOff(store: store, windowlessAlert: nil) }
        // Always set with the count that moved (`noteLaneMessageToRead`).
        let told = store.lastLaneMessageToRead ?? "(no message was kept)"
        return CallOff(
            store: store,
            windowlessAlert: RemoteWording.quitCalledOffInClosedWindow(
                repository: store.root?.lastPathComponent, told: told))
    }

    /// Show the call-off with a single OK. An app-modal alert runs from the regular run loop (C3).
    private static func tell(_ text: String, window: NSWindow? = nil) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = RemoteWording.quitCalledOffTitle
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        environment.present(alert, window, { _ in })
    }

    /// The quit goes ahead: from here on a window's close is part of it, and leaves the
    /// open-repositories list alone (`WindowRegistry.beginAppTermination`).
    private static func quit() {
        wentAhead(reply: replyToAppKit)
    }

    /// The quit goes ahead (`.terminateNow`, which passes a `reply` that does nothing, and every
    /// `reply(true)`): the window registry's closes are part of it from here, and every held quit
    /// event is answered 0 — before the reply, after which the process may end (A2b).
    static func wentAhead(reply: (Bool) -> Void) {
        storesInDraftQuit.removeAll()
        AppModel.windows.beginAppTermination()
        QuitFlow.answerHeldQuitEvents(quitting: true)
        reply(true)
    }

    private static func callOff(reportingWritesFrom request: LocalQuitRequest? = nil) {
        if refuseForCompletedWrites(request, replyPending: true) { return }
        calledOff(reply: replyToAppKit)
    }

    /// Answer held Quit Apple Events with userCanceledErr (−128) and clear this attempt.
    /// A caller that previously returned terminateLater supplies the deferred AppKit reply.
    static func calledOff(reply: (Bool) -> Void) {
        storesInDraftQuit.removeAll()
        AppModel.windows.endAppTermination()
        QuitFlow.quitEnded()
        QuitFlow.answerHeldQuitEvents(quitting: false)
        reply(false)
    }

    /// The live reply to a `.terminateLater`; the tests pass their own to `wentAhead` and
    /// `calledOff`.
    private static func replyToAppKit(_ quitting: Bool) {
        environment.reply(quitting)
    }

    /// A `QUIT <time> …` line on stderr, DEBUG only. Internal: `QuitFlow` writes its lines here too.
    static func log(_ message: String) {
        #if DEBUG
            let time = Date.now.formatted(
                .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()
                    .secondFraction(.fractional(3)))
            FileHandle.standardError.write(Data("QUIT \(time) \(message)\n".utf8))
        #endif
    }
}

