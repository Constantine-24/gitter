import Foundation

enum LocalQuitChoice: Equatable {
    case cancelQuit, keepOpen, quitGitter, showRepository(ObjectIdentifier)
}

struct LocalQuitPresentation: Equatable {
    enum Phase { case waiting, clean, attention }
    struct Row: Equatable {
        enum Status { case running, completed, attention }
        let store: ObjectIdentifier
        let mutation: LocalMutationID?
        let repository: String
        let path: String?
        let detail: String
        let status: Status
    }
    let phase: Phase
    let rows: [Row]
}

@MainActor final class LocalQuitRequest {
    private struct Operation {
        let store: RepositoryStore
        let id: LocalMutationID
        let action: String
        var outcome: LocalMutationOutcome?
    }

    private struct Lane {
        let store: RepositoryStore
        let activity: RemoteActivity
        let token: Int
        let messages: Int
        var receipt: (detail: String, status: LocalQuitPresentation.Row.Status, messageCount: Int)?
        var integration: LocalMutationID?
    }

    let waitsForLocalWork: Bool
    private(set) var stores: [RepositoryStore] = []
    private var operations: [Operation] = []
    private var lanes: [Lane] = []
    let environment: QuitFlow.Environment
    let started: ContinuousClock.Instant
    private(set) var presentation: LocalQuitPresentation?
    var confirmed = false
    var monitor: Task<Void, Never>?

    init(_ stores: [RepositoryStore], environment: QuitFlow.Environment) {
        self.environment = environment
        started = environment.now()
        waitsForLocalWork = stores.contains { $0.activeLocalMutationID != nil }
        environment.registry?.localQuitRequest = self
        for store in stores {
            enroll(store)
            let followedActivity = store.remoteActivity.flatMap { activity in
                activity.isWrite || (waitsForLocalWork && activity.kind == .pull) ? activity : nil
            }
            if let activity = followedActivity {
                lanes.append(Lane(store: store, activity: activity, token: store.laneToken, messages: store.laneMessagesToRead))
            }
            guard waitsForLocalWork else { continue }
            trackMutation(in: store)
            store.isRetainedForLocalQuit = store.activeLocalMutationID != nil || followedActivity != nil
        }
    }

    var hasUnfinishedRemoteWrite: Bool {
        lanes.contains { $0.activity.isWrite && $0.store.remoteActivity?.isWrite == true }
    }

    func enroll(_ store: RepositoryStore) {
        guard !stores.contains(where: { $0 === store }) else { return }
        stores.append(store)
        store.localQuitRequest = self
        store.setLocalQuitPending(true)
        store.registry?.localQuitRequest = self
    }

    func captureOutcomes() {
        for index in operations.indices where operations[index].outcome == nil {
            let operation = operations[index]
            operations[index].outcome = operation.store.localMutationOutcome(for: operation.id)
        }
    }

    func trackMutation(in store: RepositoryStore, fromPull: Bool = false) {
        guard let id = store.activeLocalMutationID,
              !operations.contains(where: { $0.store === store && $0.id == id }) else { return }
        let action = store.activeLocalMutationActionName ?? (fromPull ? LocalQuitWording.pull : LocalQuitWording.operation)
        operations.append(Operation(store: store, id: id, action: action))
        if fromPull, let index = lanes.firstIndex(where: { $0.store === store && $0.activity.kind == .pull }) {
            lanes[index].integration = id
        }
    }

    func recordLaneEnding(in store: RepositoryStore, lane: RemoteLane, detail: String, needsAttention: Bool) {
        guard let index = lanes.firstIndex(where: { $0.store === store && $0.token == lane.token }),
              lanes[index].receipt == nil else { return }
        lanes[index].receipt = (detail, needsAttention ? .attention : .completed, store.laneMessagesToRead)
    }

    /// The write can already have handed its lane to a recovery fetch or lost its window.
    var writesNeedingAttention: [(store: RepositoryStore, detail: String, messageCount: Int)] {
        lanes.compactMap { lane in
            guard lane.activity.isWrite, let receipt = lane.receipt, receipt.status == .attention else { return nil }
            return (lane.store, receipt.detail, receipt.messageCount)
        }
    }

    func current() -> LocalQuitPresentation {
        captureOutcomes()
        typealias Row = LocalQuitPresentation.Row
        func row(_ store: RepositoryStore, _ id: LocalMutationID?, _ detail: String, _ status: Row.Status) -> Row {
            Row(store: ObjectIdentifier(store), mutation: id,
                repository: store.root?.lastPathComponent ?? LocalQuitWording.repository,
                path: store.root?.path, detail: detail, status: status)
        }
        var rows = operations.map { operation in
            let store = operation.store
            if let outcome = operation.outcome {
                let detail = outcome.resultText ?? (outcome.confirmation == nil ? LocalQuitWording.completed(operation.action) : LocalQuitWording.confirmation)
                return row(store, operation.id, detail, outcome.disposition == .completed ? .completed : .attention)
            }
            guard store.activeLocalMutationID == operation.id else {
                return row(store, operation.id, LocalQuitWording.unverified, .attention)
            }
            return row(store, operation.id, LocalQuitWording.running(operation.action), .running)
        }
        for lane in lanes {
            let store = lane.store
            if let receipt = lane.receipt {
                rows.append(row(store, nil, receipt.detail, receipt.status))
            } else if store.laneMessagesToRead != lane.messages {
                rows.append(row(store, nil, store.lastLaneMessageToRead ?? LocalQuitWording.unverified, .attention))
            } else if lane.activity.kind == .pull && lane.integration == nil {
                let running = store.laneToken == lane.token && store.remoteActivity?.kind == .pull
                let detail = running ? LocalQuitWording.running(LocalQuitWording.pull)
                    : LocalQuitWording.unverified
                rows.append(row(store, nil, detail, running ? .running : .attention))
            }
        }
        if rows.contains(where: { $0.status == .running }) {
            guard environment.now() - started >= environment.localWaitBound else {
                return LocalQuitPresentation(phase: .waiting, rows: rows)
            }
            rows = rows.map { item in
                guard item.status == .running else { return item }
                let action = operations.first { ObjectIdentifier($0.store) == item.store && $0.id == item.mutation }?.action
                return Row(store: item.store, mutation: item.mutation, repository: item.repository,
                           path: item.path, detail: LocalQuitWording.timedOut(action ?? LocalQuitWording.pull), status: .attention)
            }
        }
        return LocalQuitPresentation(phase: rows.contains { $0.status == .attention } ? .attention : .clean, rows: rows)
    }

    func display(_ state: LocalQuitPresentation) {
        guard state != presentation else { return }
        presentation = state
        environment.presentLocal(state) { [weak self] choice in
            guard let self, presentation == state else { return }
            QuitFlow.choose(choice, for: self)
        }
    }

    func releaseAdmission() {
        if environment.registry?.localQuitRequest === self { environment.registry?.localQuitRequest = nil }
        for store in stores {
            if store.registry?.localQuitRequest === self { store.registry?.localQuitRequest = nil }
            if store.localQuitRequest === self {
                store.localQuitRequest = nil
                store.setLocalQuitPending(false)
            }
        }
    }

    func dismiss(revealing owner: ObjectIdentifier? = nil) {
        monitor?.cancel()
        if presentation != nil { environment.dismissLocal() }
        let affected = Set(presentation?.rows.filter { $0.status == .attention }.map(\.store) ?? [])
        for store in stores {
            let id = ObjectIdentifier(store)
            if store.isHidden, id != owner, affected.contains(id) { store.registry?.show(store) }
            store.isRetainedForLocalQuit = false
        }
        releaseAdmission()
    }
}
