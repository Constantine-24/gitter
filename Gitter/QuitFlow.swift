import AppKit

/// Local writes settle on the regular event loop, before AppKit enters its termination run loop.
@MainActor
enum QuitFlow {
    enum Reason: String, Sendable {
        case menu, appleEvent, harness, launchRefusal, delegate
    }

    enum Outcome: Equatable, Sendable {
        /// AppKit termination was scheduled. A superseded or timed-out request can expire before delivery.
        case terminateCalled
        case localWork
        case remoteWriteNeedsAttention
        /// A quit was already under way; nothing was done.
        case ignoredAlreadyUnderWay
        /// A sheet was still attached at the bound; the app keeps running.
        case sheetsStillAttached
        /// A confirmed clipboard patch still needs to deliver its outcome.
        case applyingClipboardPatch
        case writingHostedReview
        case editingHostedDraft
        case editingHostedSummary
    }

    /// From a request (or `applicationShouldTerminate`) until the quit ends: the app goes, or
    /// `QuitGuard` calls it off (`quitEnded`), or one of the flow's bounds passes.
    private(set) static var isUnderWay = false

    private static var local: LocalQuitRequest?
    private static var intent: UUID?
    private static var awaitingDelegate = false

    /// How many times `applicationShouldTerminate` has been reached: the flow compares it across
    /// its terminate to tell whether AppKit asked.
    private static var delegateAsks = 0

    /// What the flow touches outside itself: the seams its tests inject.
    @MainActor struct Environment {
        var stores: @MainActor () -> [RepositoryStore]
        /// Whether any visible window still has a sheet attached — what AppKit refuses a quit over.
        var sheetsAttached: @MainActor () -> Bool
        var terminate: @MainActor () -> Void
        var beep: @MainActor () -> Void
        var poll: Duration = .milliseconds(20)
        /// How long the sheets may take to go (M1.5 measured 0.27–0.29 s); and how long AppKit
        /// may take to ask the delegate after the terminate before the flow gives up on it.
        var bound: Duration = .seconds(2)

        var registry: WindowRegistry?
        var scheduleTermination: @MainActor (@escaping @MainActor () -> Void) -> Void = { $0() }
        var now: @MainActor () -> ContinuousClock.Instant = { .now }
        var localWaitBound: Duration = QuitGuard.waitBound
        var presentLocal: @MainActor (LocalQuitPresentation, @escaping @MainActor (LocalQuitChoice) -> Void) -> Void = {
            LocalQuitPanel.shared.present($0, choose: $1)
        }
        var dismissLocal: @MainActor () -> Void = { LocalQuitPanel.shared.dismiss() }

        static var live: Environment {
            Environment(
                stores: { AppModel.quitStores() },
                sheetsAttached: { NSApp.windows.contains { $0.isVisible && $0.attachedSheet != nil } },
                terminate: { NSApp.terminate(nil) }, beep: { NSSound.beep() }, registry: AppModel.windows,
                scheduleTermination: { deliver in
                    // A nested AppKit termination loop can drain main-actor work only outside a main-queue job.
                    let timer = Timer(timeInterval: 0, repeats: false) { _ in
                        MainActor.assumeIsolated { deliver() }
                    }
                    RunLoop.main.add(timer, forMode: .default)
                })
        }
    }

    /// Quits, as `reason` asks: the entry points call this.
    static func request(_ reason: Reason) {
        let environment = Environment.live
        guard begin(reason, environment: environment) == nil, let intent else { return }
        Task { await terminate(reason, intent: intent, environment: environment) }
    }

    static func run(_ reason: Reason, environment: Environment) async -> Outcome {
        if let outcome = begin(reason, environment: environment) { return outcome }
        guard let intent else { return .ignoredAlreadyUnderWay }
        return await terminate(reason, intent: intent, environment: environment)
    }

    private static func refusal(_ stores: [RepositoryStore]) -> Outcome? {
        if QuitGuard.refuseWhileApplyingClipboardPatch(stores) { return .applyingClipboardPatch }
        if QuitGuard.refuseWhileWritingHostedReview(stores) { return .writingHostedReview }
        if QuitGuard.refuseWhileEditingHostedDraft(stores) { return .editingHostedDraft }
        if QuitGuard.refuseWhileEditingHostedSummary(stores) { return .editingHostedSummary }
        return nil
    }

    private static func begin(_ reason: Reason, environment: Environment) -> Outcome? {
        guard !isUnderWay else {
            QuitGuard.log("quit: asked (\(reason.rawValue)) while a quit is under way; ignored")
            return .ignoredAlreadyUnderWay
        }
        quitEnded()
        let stores = environment.stores()
        if let refused = refusal(stores) { return refused }
        intent = UUID()
        isUnderWay = true
        let request = LocalQuitRequest(stores, environment: environment)
        local = request
        guard request.waitsForLocalWork else { return nil }
        request.monitor = Task {
            while local === request, !request.confirmed, !Task.isCancelled {
                if !update(request) { break }
                try? await Task.sleep(for: environment.poll)
            }
        }
        return .localWork
    }

    @discardableResult
    private static func update(_ request: LocalQuitRequest) -> Bool {
        let state = request.current()
        if state.phase == .attention {
            request.confirmed = false
            intent = nil
            awaitingDelegate = false
            isUnderWay = false
            request.releaseAdmission()
            answerHeldQuitEvents(quitting: false)
        }
        request.display(state)
        return state.phase == .waiting || (state.phase == .clean && request.hasUnfinishedRemoteWrite)
    }

    static func choose(_ choice: LocalQuitChoice, for request: LocalQuitRequest) {
        guard local === request, let shown = request.presentation, !request.confirmed else { return }
        switch (choice, shown.phase) {
        case (.cancelQuit, .waiting), (.keepOpen, .clean), (.keepOpen, .attention):
            quitEnded()
            answerHeldQuitEvents(quitting: false)
        case (.showRepository(let owner), .attention):
            let affected = shown.rows.filter { $0.status == .attention }
            guard let row = affected.first(where: { $0.store == owner }),
                  let store = request.stores.first(where: { ObjectIdentifier($0) == owner }),
                  let registry = store.registry else { return }
            if Set(affected.map(\.store)).count == 1 { quitEnded(revealing: owner) }
            if let path = row.path, store.isClosed || store.root?.path != path || registry.window(of: store) == nil {
                registry.open(URL(fileURLWithPath: path), kind: .recentOrFinder, front: nil)
            } else {
                registry.show(store)
            }
        case (.quitGitter, .clean):
            guard request.current() == shown, let intent else {
                update(request)
                return
            }
            request.confirmed = true
            request.monitor?.cancel()
            request.environment.dismissLocal()
            Task { await terminate(.menu, intent: intent, environment: request.environment) }
        default: break
        }
    }

    private static func terminate(_ reason: Reason, intent token: UUID, environment: Environment) async -> Outcome {
        guard intent == token else { return .ignoredAlreadyUnderWay }
        let stores = environment.stores()
        if let refused = refusal(stores) { return refused }
        if let outcome = attentionAtHandoff() { return outcome }
        let open = stores.count { $0.activeSheet != nil || $0.hostedReview?.hasOpenSheet == true }
        QuitGuard.log("quit: asked (\(reason.rawValue)); closing \(open) sheet(s)")
        for store in stores {
            store.activeSheet = nil
            store.hostedReview?.cancelRequestLink()
            store.hostedReview?.cancelSubmission()
        }

        let closing = environment.now()
        while environment.sheetsAttached() {
            guard intent == token else { return .ignoredAlreadyUnderWay }
            if let outcome = attentionAtHandoff() { return outcome }
            guard environment.now() - closing < environment.bound else {
                QuitGuard.log("quit: a sheet did not close")
                environment.beep()
                quitEnded()
                answerHeldQuitEvents(quitting: false)
                return .sheetsStillAttached
            }
            try? await Task.sleep(for: environment.poll)
        }

        guard intent == token else { return .ignoredAlreadyUnderWay }
        if let outcome = attentionAtHandoff() { return outcome }
        QuitGuard.log("quit: no sheet attached after \(environment.now() - closing); terminating")
        let asksBefore = delegateAsks
        var canceledBeforeDelivery: Outcome?
        environment.scheduleTermination {
            guard intent == token, delegateAsks == asksBefore, !awaitingDelegate else { return }
            canceledBeforeDelivery = attentionAtHandoff()
            guard canceledBeforeDelivery == nil else { return }
            awaitingDelegate = true
            environment.terminate()
        }
        let scheduled = environment.now()
        while delegateAsks == asksBefore, intent == token {
            // After delivery, the matching delegate must be able to cancel with the result still available.
            let timedOut = environment.now() - scheduled >= environment.bound
            if !awaitingDelegate || timedOut, let outcome = attentionAtHandoff() { return outcome }
            if timedOut {
                // Treat an unanswered request at the bound as dropped. The delegate has no request ID,
                // and a later direct Quit must be able to start a fresh request.
                QuitGuard.log("quit: AppKit did not ask")
                quitEnded()
                answerHeldQuitEvents(quitting: false)
                return .terminateCalled
            }
            try? await Task.sleep(for: environment.poll)
        }
        return canceledBeforeDelivery ?? .terminateCalled
    }

    private static func attentionAtHandoff() -> Outcome? {
        guard let local else { return nil }
        if local.waitsForLocalWork {
            guard local.confirmed, local.current().phase == .attention else { return nil }
            update(local)
            return .localWork
        }
        return QuitGuard.refuseForCompletedWrites(local) ? .remoteWriteNeedsAttention : nil
    }

    static func applicationShouldTerminate(environment: Environment = .live) -> NSApplication.TerminateReply {
        if isUnderWay {
            guard awaitingDelegate else { return .terminateCancel }
        } else if begin(.delegate, environment: environment) != nil {
            return .terminateCancel
        }
        delegateWasAsked()
        if attentionAtHandoff() != nil { return .terminateCancel }
        return QuitGuard.shouldTerminate(environment.stores(), request: local)
    }

    static func delegateWasAsked() {
        delegateAsks &+= 1
        awaitingDelegate = false
        isUnderWay = true
    }

    static func quitEnded(revealing owner: ObjectIdentifier? = nil) {
        let request = local
        local = nil
        request?.dismiss(revealing: owner)
        intent = nil
        awaitingDelegate = false
        isUnderWay = false
    }
}
