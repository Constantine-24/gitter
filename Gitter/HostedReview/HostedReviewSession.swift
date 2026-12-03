import Foundation
import GitCore
import Observation

@MainActor
@Observable
final class HostedReviewSession {
    enum Issue: Equatable {
        case noProject, noConnection, chooseAnotherProject, chooseAnotherAccount
        case review(HostedReviewError)
        case http(Int)
        case draftStorage, busy, draftEditorOpen, replyEditorOpen, unsettledSummary, invalidDraft, reconcile

        init(error: Error) {
            if let review = error as? HostedReviewError { self = .review(review) }
            else if let http = error as? HostedHTTPError { self = .http(http.status) }
            else { self = .review(.invalidResponse) }
        }
    }

    struct Confirmation: Identifiable {
        let id = UUID()
        let project: HostedProject
        let connection: HostedConnection
        let number: Int
        let revision: HostedRevision
        let drafts: [HostedDraft]
        let summary: String
        let verdict: HostedVerdict
        let approvalOnly: Bool
        let writeGeneration: UUID?
    }

    struct RequestLink: Identifiable {
        let id = UUID()
        let project: HostedProject
        let connection: HostedConnection
    }

    struct ThreadReply: Identifiable {
        let id = UUID()
        let actions: HostedThreadActions
        fileprivate let revision: HostedRevision
        fileprivate var writeGeneration: UUID?
    }

    enum ThreadOutcome: Equatable {
        case replyPosted, resolved, reopened
    }

    enum DraftOutcome { case saved, deleted }

    private struct Target {
        let project: HostedProject
        let connection: HostedConnection
        let number: Int

        var scope: HostedDraftScope {
            HostedDraftScope(project: project, accountID: connection.identity.id, number: number)
        }
    }

    private struct LoadedReview {
        let snapshot: HostedReviewSnapshot
        let remoteDrafts: [HostedDraft]
    }

    private let remotes: [Remote]
    private let services: HostedReviewServices
    private let allowsWrite: () -> Bool
    private(set) var projects: [HostedProject]
    private(set) var project: HostedProject?
    private(set) var connection: HostedConnection?
    private(set) var requests: [HostedRequest] = []
    private(set) var number: Int?
    private(set) var selectedPath: Data?
    private(set) var isReading = false
    private(set) var isWriting = false
    var isDraftEditorOpen = false
    private(set) var hasUnsettledSummary = false
    private(set) var summaryContextExpired = false
    private(set) var requestLink: RequestLink?
    private(set) var issue: Issue?
    private(set) var confirmation: Confirmation?
    private(set) var threadReply: ThreadReply?
    private(set) var threadOutcome: ThreadOutcome?
    private(set) var draftOutcome: DraftOutcome?
    private(set) var submission: HostedSubmission?
    private var submissionAttempt: UUID?
    private var selectedVerdict: HostedVerdict = .comment
    private var loaded: LoadedReview?
    private(set) var inlineFeedback = HostedReviewInlineFeedback()
    private(set) var hasLoadedRequests = false
    private var pendingConnectionsChange = false
    private var local = HostedDraftRecord()
    private var reconciledUncertainty: UUID?
    private var requiresRefresh = false
    private var latestRead = UUID()
    @ObservationIgnored private(set) var readTask: Task<Void, Never>?

    init(remotes: [Remote], services: HostedReviewServices, allowsWrite: @escaping () -> Bool = { true }) {
        self.remotes = remotes
        self.services = services
        self.allowsWrite = allowsWrite
        projects = HostedRemote.candidates(remotes: remotes, connections: services.connections())
        if projects.isEmpty { issue = .noProject }
    }

    var connections: [HostedConnection] {
        guard let project else { return [] }
        return services.connections().filter { $0.provider == project.provider && $0.baseURL == project.baseURL }
    }

    var snapshot: HostedReviewSnapshot? { loaded?.snapshot }
    var drafts: [HostedDraft] { project?.provider == .gitHub ? local.drafts : loaded?.remoteDrafts ?? [] }
    var recoveryDrafts: [HostedDraft] { local.recoveryDrafts ?? [] }
    var replyRecoveries: [HostedReplyRecovery] { local.replyRecoveries ?? [] }
    var resolutionAttempt: HostedResolutionAttempt? {
        guard let attempt = local.resolutionAttempt, attempt.id == local.uncertainty else { return nil }
        return attempt
    }
    var selectedFile: HostedFile? {
        snapshot?.files.first { Data($0.displayPath.utf8) == selectedPath }
    }
    var summary: String {
        get { local.summary }
        set {
            guard canEdit, let target, !sameText(local.summary, newValue) else { return }
            let displayedSummary = local.summary
            updateLocal(for: target) { record in
                guard sameText(displayedSummary, record.summary) else {
                    setLocal(record)
                    throw HostedReviewError.draftsChanged
                }
                record.summary = newValue
            }
        }
    }
    var verdict: HostedVerdict {
        get { selectedVerdict }
        set {
            guard canEdit, snapshot?.verdicts.contains(newValue) == true else { return }
            selectedVerdict = newValue
        }
    }
    var needsReconciliation: Bool { local.uncertainty != nil }
    var reconciled: Bool {
        guard let uncertainty = local.uncertainty else { return false }
        return uncertainty == reconciledUncertainty
    }
    private var canWriteReview: Bool {
        allowsWrite() && !isReading && !isWriting && confirmation == nil && requestLink == nil && !needsReconciliation
            && !requiresRefresh && !summaryContextExpired && snapshot?.request.isOpen == true
    }
    var canEdit: Bool { canWriteReview && threadReply == nil }
    var canPostThreadReply: Bool { canWriteReview && threadReply != nil && !hasUnsettledSummary }
    var hasOpenEditor: Bool { isDraftEditorOpen || threadReply != nil }
    var hasOpenSheet: Bool { hasOpenEditor || confirmation != nil || requestLink != nil }
    var canNavigate: Bool { !isWriting && !hasOpenSheet }
    var canChangeTarget: Bool { canNavigate && !hasUnsettledSummary }
    var canOpenRequestLink: Bool { canChangeTarget && project != nil && connection != nil && allowsWrite() }
    var presentedSubmission: HostedSubmission? {
        guard local.uncertainty == nil || local.uncertainty == submissionAttempt else { return nil }
        return submission
    }
    var presentedIssue: Issue? {
        hasUnsettledSummary && issue == .review(.draftsChanged) ? .unsettledSummary : issue
    }
    var canPrepareSubmission: Bool {
        guard canEdit, !isDraftEditorOpen, !hasUnsettledSummary, let snapshot, snapshot.verdicts.contains(verdict), !canRetryApproval,
              drafts.allSatisfy({ $0.requiresBrowser != true && draftIsCurrent($0, in: snapshot) })
        else { return false }
        let hasSummary = hasText(summary)
        guard snapshot.supportsSummary || !hasSummary else { return false }
        switch (project?.provider, verdict) {
        case (_, .approve): return true
        case (.gitHub, _): return hasSummary
        case (_, .requestChanges): return true
        case (_, .comment): return hasSummary || !drafts.isEmpty
        }
    }
    var canRetryApproval: Bool {
        guard canEdit, !isDraftEditorOpen, !hasUnsettledSummary, let snapshot, local.retryApproval == snapshot.revision else { return false }
        return snapshot.verdicts.contains(.approve) && drafts.isEmpty && !hasText(summary)
    }

    func canKeepDraftAnchor(_ draft: HostedDraft) -> Bool {
        guard draft.requiresBrowser != true, let snapshot else { return false }
        return draftIsCurrent(draft, in: snapshot)
    }

    func selectProject(_ project: HostedProject) {
        guard canChangeTarget, projects.contains(project), self.project != project else { return }
        clearTarget()
        self.project = project
        if connections.count == 1, let account = connections.first { selectConnection(account) }
        else if connections.isEmpty { issue = .noConnection }
    }

    func selectConnection(_ connection: HostedConnection) {
        guard canChangeTarget, self.connection != connection, connections.contains(connection) else { return }
        clearTarget()
        self.connection = connection
        refresh()
    }

    func selectRequest(_ number: Int) {
        guard canChangeTarget, connection != nil, number > 0, self.number != number else { return }
        clearRequest()
        self.number = number
        startRead(includeRequests: false)
    }

    func beginRequestLink() {
        guard canOpenRequestLink, let project, let connection else { return }
        requestLink = RequestLink(project: project, connection: connection)
    }

    func submitRequestLink(_ url: String, presented: RequestLink) -> Bool {
        guard requestLink?.id == presented.id, allowsWrite(), !hasUnsettledSummary,
              let number = HostedRemote.requestNumber(from: url, in: presented.project) else { return false }
        requestLink = nil
        // Settings can change while the sheet is visible. Resolve the current project and account
        // again before starting a request linked to the context the sheet showed.
        connectionsChanged()
        guard project == presented.project, connection == presented.connection else { return false }
        if self.number == number { refresh() }
        else { selectRequest(number) }
        return true
    }

    func cancelRequestLink(_ presented: RequestLink? = nil) {
        guard let requestLink, presented == nil || presented?.id == requestLink.id else { return }
        self.requestLink = nil
        applyPendingConnectionChanges()
    }

    func connectionsChanged() {
        pendingConnectionsChange = true
        checkUnsettledSummaryContext()
        applyPendingConnectionChanges()
    }

    func setSummaryUnsettled(_ unsettled: Bool, for scope: HostedDraftScope) {
        guard target?.scope == scope, hasUnsettledSummary != unsettled else { return }
        hasUnsettledSummary = unsettled
        checkUnsettledSummaryContext()
        if !unsettled {
            if issue == .unsettledSummary { issue = nil }
            applyPendingConnectionChanges()
        }
    }

    private func checkUnsettledSummaryContext() {
        guard hasUnsettledSummary, pendingConnectionsChange, let target else {
            summaryContextExpired = false
            return
        }
        let connected = services.connections()
        summaryContextExpired = !connected.contains(target.connection)
            || !HostedRemote.candidates(remotes: remotes, connections: connected).contains(target.project)
    }

    private func applyPendingConnectionChanges() {
        guard canChangeTarget, pendingConnectionsChange else { return }
        pendingConnectionsChange = false
        projects = HostedRemote.candidates(remotes: remotes, connections: services.connections())
        if let project, !projects.contains(project) {
            clearTarget()
            self.project = nil
            issue = .chooseAnotherProject
        } else if let connection, !connections.contains(connection) {
            clearTarget()
            issue = .chooseAnotherAccount
        }
        if projects.isEmpty { issue = .noProject }
        else if project != nil, connections.isEmpty { issue = .noConnection }
        else if issue == .noConnection || issue == .noProject || issue == .draftEditorOpen || issue == .replyEditorOpen { issue = nil }
    }

    func selectPath(_ path: Data?) {
        guard canNavigate, path == nil || snapshot?.files.contains(where: { Data($0.displayPath.utf8) == path }) == true
        else { return }
        selectedPath = path
    }

    func refresh() { startRead(includeRequests: true) }

    private func startRead(includeRequests: Bool) {
        guard canChangeTarget, let project, let connection else { return }
        cancelRead()
        issue = nil
        isReading = true
        let readID = latestRead
        let target = self.target
        let needsRoster = includeRequests || !hasLoadedRequests
        if needsRoster { hasLoadedRequests = false }
        reconciledUncertainty = nil
        readTask = Task { [weak self] in
            guard let self, readID == latestRead, !Task.isCancelled else { return }
            defer {
                if readID == latestRead {
                    isReading = false
                    readTask = nil
                }
            }
            do {
                // Recovery text belongs to this local scope even when the provider read fails.
                if let target {
                    do { setLocal(try loadLocal(for: target)) }
                    catch { setIssue(error) }
                }
                let client = try await verifiedClient(for: connection)
                async let requests: [HostedRequest]? = needsRoster ? client.openRequests(in: project) : nil
                if let target {
                    do { try await reloadReview(target, with: client, readID: readID) }
                    catch {
                        guard readID == latestRead, !Task.isCancelled else { return }
                        setIssue(error)
                    }
                }
                if let requests = try await requests {
                    try Task.checkCancellation()
                    guard readID == latestRead else { return }
                    self.requests = requests
                    hasLoadedRequests = true
                }
            } catch {
                guard readID == latestRead, !Task.isCancelled, issue == nil else { return }
                setIssue(error)
            }
        }
    }

    func cancelRead() {
        latestRead = UUID()
        readTask?.cancel()
        readTask = nil
        isReading = false
    }

    func reportBusy() { issue = .busy }
    func reportEditorOpen() { issue = threadReply == nil ? .draftEditorOpen : .replyEditorOpen }
    func reportUnsettledSummary() {
        if issue != .review(.draftsChanged) { issue = .unsettledSummary }
    }

    func acknowledgeReconciliation() {
        guard allowsWrite(), !isReading, canNavigate, reconciled, let target,
              services.connections().contains(target.connection) else { return }
        guard !services.writeGate.contains(target.scope) else { reportBusy(); return }
        do {
            var current = try loadLocal(for: target)
            guard current.uncertainty == reconciledUncertainty, current.writeGeneration == local.writeGeneration else {
                setLocal(current)
                issue = .reconcile
                return
            }
            current.uncertainty = nil
            current.resolutionAttempt = nil
            try saveLocal(current, for: target)
            reconciledUncertainty = nil
            issue = nil
        } catch { setIssue(error) }
    }

    func clearRecoveryDrafts() {
        guard allowsWrite(), !isReading, canNavigate, !recoveryDrafts.isEmpty, let target else { return }
        let displayed = recoveryDrafts
        updateLocal(for: target) { record in
            guard sameDrafts(displayed, record.recoveryDrafts ?? []) else { throw HostedReviewError.draftsChanged }
            record.recoveryDrafts = nil
        }
    }

    func clearReplyRecovery(_ id: UUID) {
        guard allowsWrite(), !isReading, canNavigate, let target,
              let displayed = replyRecoveries.first(where: { $0.id == id }) else { return }
        updateLocal(for: target) { record in
            guard var copies = record.replyRecoveries, let index = copies.firstIndex(where: { $0.id == id }),
                  copies[index].target == displayed.target, sameText(copies[index].body, displayed.body)
            else { throw HostedReviewError.threadChanged }
            copies.remove(at: index)
            record.replyRecoveries = copies.isEmpty ? nil : copies
        }
    }

    func canReply(to actions: HostedThreadActions) -> Bool {
        canEdit && canChangeTarget && currentThreadActions(for: actions, in: snapshot) != nil
    }

    func beginThreadReply(to actions: HostedThreadActions) {
        guard canReply(to: actions), let snapshot else { return }
        issue = nil
        threadReply = ThreadReply(actions: actions, revision: snapshot.revision, writeGeneration: local.writeGeneration)
    }

    func cancelThreadReply(_ presented: ThreadReply) {
        guard !isWriting, threadReply?.id == presented.id else { return }
        self.threadReply = nil
        if issue == .replyEditorOpen { issue = nil }
        applyPendingConnectionChanges()
    }

    func postThreadReply(_ text: String, presented: ThreadReply) async -> Bool {
        guard canPostThreadReply, let editor = threadReply, editor.id == presented.id else { return false }
        guard hasText(text) else { issue = .invalidDraft; return false }
        return await writeThread(.reply(text), on: editor.actions, revision: editor.revision,
                                 writeGeneration: editor.writeGeneration)
    }

    func canSetThreadResolved(_ desired: Bool, on actions: HostedThreadActions) -> Bool {
        guard canEdit, canChangeTarget, let current = currentThreadActions(for: actions, in: snapshot)
        else { return false }
        return current.resolution == actions.resolution && current.canSetResolved(desired)
    }

    func setThreadResolved(_ desired: Bool, on actions: HostedThreadActions) async -> Bool {
        guard canSetThreadResolved(desired, on: actions), let snapshot else { return false }
        return await writeThread(.setResolved(desired), on: actions, revision: snapshot.revision,
                                 writeGeneration: local.writeGeneration)
    }

    func saveDraft(body: String, anchor: HostedLineAnchor?, editing: HostedDraft? = nil) async -> Bool {
        guard canEdit, let target, let snapshot else { return false }
        guard editing?.requiresBrowser != true else {
            issue = .review(.unsupported)
            return false
        }
        let isGitHub = target.project.provider == .gitHub
        guard hasText(body), !(isGitHub && anchor == nil), !(editing?.anchor != nil && anchor == nil),
              anchor.map({ contains($0, in: snapshot) }) ?? true else {
            issue = .invalidDraft
            return false
        }
        let draft = HostedDraft(id: editing?.id ?? (isGitHub ? UUID().uuidString : ""), body: body,
                                anchor: anchor, revision: snapshot.revision)
        if isGitHub {
            return updateLocal(for: target) { record in
                if let editing {
                    guard let index = record.drafts.firstIndex(where: { sameDraft($0, editing) }) else {
                        throw HostedReviewError.draftsChanged
                    }
                    record.drafts[index] = draft
                } else {
                    record.drafts.append(draft)
                }
            }
        }

        return await editRemoteDraft(target, snapshot: snapshot, editing: editing, attempted: draft) { client in
            _ = try await client.saveDraft(in: target.project, number: target.number, draft: draft, replacing: editing)
        }
    }

    func deleteDraft(_ draft: HostedDraft) async -> Bool {
        guard canEdit, let target, let snapshot else { return false }
        guard draft.requiresBrowser != true else {
            issue = .review(.unsupported)
            return false
        }
        if target.project.provider == .gitHub {
            return updateLocal(for: target) { record in
                guard let index = record.drafts.firstIndex(where: { sameDraft($0, draft) }) else {
                    throw HostedReviewError.draftsChanged
                }
                record.drafts.remove(at: index)
            }
        }

        return await editRemoteDraft(target, snapshot: snapshot, editing: draft) { client in
            try await client.deleteDraft(in: target.project, number: target.number, draft: draft)
        }
    }

    func prepareSubmission(approvalOnly: Bool = false) {
        guard approvalOnly ? canRetryApproval : canPrepareSubmission, let target, let snapshot else { return }
        confirmation = Confirmation(
            project: target.project, connection: target.connection, number: target.number, revision: snapshot.revision,
            drafts: approvalOnly ? [] : drafts, summary: approvalOnly ? "" : summary,
            verdict: approvalOnly ? .approve : verdict, approvalOnly: approvalOnly, writeGeneration: local.writeGeneration)
    }

    func cancelSubmission() {
        confirmation = nil
        applyPendingConnectionChanges()
    }

    @discardableResult
    func confirmSubmission(_ presented: Confirmation? = nil) -> Task<Void, Never>? {
        guard !hasUnsettledSummary, let plan = confirmation, presented?.id ?? plan.id == plan.id,
              let target, snapshot?.revision == plan.revision,
              plan.project == target.project, plan.connection == target.connection, plan.number == target.number
        else { return nil }
        cancelSubmission()
        guard project == target.project, connection == target.connection, number == target.number,
              beginWrite(for: target) else { return nil }
        return Task {
            defer { endWrite(for: target) }
            await submit(plan, to: target)
        }
    }

    private var target: Target? {
        guard let project, let connection, let number else { return nil }
        return Target(project: project, connection: connection, number: number)
    }

    private func clearTarget() {
        clearRequest()
        connection = nil
        requests = []
        hasLoadedRequests = false
    }

    private func clearRequest() {
        cancelRead()
        number = nil
        selectedPath = nil
        loaded = nil
        inlineFeedback = HostedReviewInlineFeedback()
        requiresRefresh = false
        local = HostedDraftRecord()
        reconciledUncertainty = nil
        issue = nil
        submission = nil
        submissionAttempt = nil
        threadOutcome = nil
        draftOutcome = nil
        selectedVerdict = .comment
    }

    private func verifiedClient(for connection: HostedConnection) async throws -> any HostedReviewClient {
        let client = try services.makeClient(connection)
        guard try await client.identity().id == connection.identity.id else { throw HostedReviewError.credentials }
        try Task.checkCancellation()
        return client
    }

    private func reloadReview(_ target: Target, with client: any HostedReviewClient, readID: UUID) async throws {
        let before = try loadLocal(for: target)
        let startedIdle = !services.writeGate.contains(target.scope)
        let review = try await readReview(target, with: client)
        try Task.checkCancellation()
        guard readID == latestRead else { return }
        let record = try loadLocal(for: target)
        apply(review, local: record)
        if startedIdle, !services.writeGate.contains(target.scope),
           before.uncertainty == record.uncertainty, before.writeGeneration == record.writeGeneration {
            reconciledUncertainty = record.uncertainty
        }
    }

    private func readReview(_ target: Target, with client: any HostedReviewClient) async throws -> LoadedReview {
        async let snapshot = client.snapshot(in: target.project, number: target.number)
        async let drafts = client.pendingDrafts(in: target.project, number: target.number)
        let (review, pending) = try await (snapshot, drafts)
        guard review.request.number == target.number else { throw HostedReviewError.invalidResponse }
        return LoadedReview(snapshot: review, remoteDrafts: pending)
    }

    private func apply(_ review: LoadedReview, local: HostedDraftRecord) {
        let wasLoaded = loaded != nil
        loaded = review
        requiresRefresh = false
        self.local = local
        updateInlineFeedback()
        if let selectedPath, !review.snapshot.files.contains(where: { Data($0.displayPath.utf8) == selectedPath }) {
            self.selectedPath = nil
        }
        if !wasLoaded, selectedPath == nil, let file = review.snapshot.files.first { selectedPath = Data(file.displayPath.utf8) }
        if !review.snapshot.verdicts.contains(verdict) { selectedVerdict = .comment }
        if needsReconciliation { issue = .reconcile }
    }

    private func draftIsCurrent(_ draft: HostedDraft, in snapshot: HostedReviewSnapshot) -> Bool {
        guard let anchor = draft.anchor else { return true }
        return draft.revision == snapshot.revision && contains(anchor, in: snapshot)
    }

    private func contains(_ anchor: HostedLineAnchor, in snapshot: HostedReviewSnapshot) -> Bool {
        let gitLab = project?.provider == .gitLab
        func pathBytes(_ path: String?, fallback: String?) -> Data? {
            (path ?? (gitLab ? fallback : nil)).map { Data($0.utf8) }
        }
        let old = pathBytes(anchor.oldPath, fallback: anchor.newPath)
        let new = pathBytes(anchor.newPath, fallback: anchor.oldPath)
        return snapshot.files.contains { file in
            guard pathBytes(file.oldPath, fallback: file.newPath) == old,
                  pathBytes(file.newPath, fallback: file.oldPath) == new else { return false }
            return file.parsedDiff?.hunks.contains { hunk in
                hunk.lines.contains { $0.kind != .noNewline && $0.oldNumber == anchor.oldLine && $0.newNumber == anchor.newLine }
            } == true
        }
    }

    private struct DraftStorageError: Error {}

    private func updateInlineFeedback() {
        guard let snapshot, let provider = project?.provider else { return }
        inlineFeedback = HostedReviewInlineFeedback(snapshot: snapshot, drafts: drafts, provider: provider)
    }

    private func setLocal(_ record: HostedDraftRecord) {
        let draftsChanged = project?.provider == .gitHub && !sameDrafts(local.drafts, record.drafts)
        local = record
        if draftsChanged { updateInlineFeedback() }
    }

    private func loadLocal(for target: Target) throws -> HostedDraftRecord {
        do { return try services.drafts.load(target.scope) }
        catch { throw DraftStorageError() }
    }

    private func saveLocal(_ record: HostedDraftRecord, for target: Target) throws {
        do { try services.drafts.save(record, for: target.scope) }
        catch { throw DraftStorageError() }
        setLocal(record)
    }

    private func setIssue(_ error: Error) {
        issue = error is DraftStorageError ? .draftStorage : Issue(error: error)
        if isStaleDraftFailure(error) || (error as? HostedReviewError) == .threadChanged { requiresRefresh = true }
    }

    @discardableResult
    private func updateLocal(for target: Target, _ update: (inout HostedDraftRecord) throws -> Void) -> Bool {
        guard !services.writeGate.contains(target.scope) else { reportBusy(); return false }
        do {
            var current = try loadLocal(for: target)
            guard current.uncertainty == nil else {
                setLocal(current)
                issue = .reconcile
                return false
            }
            try update(&current)
            try saveLocal(current, for: target)
            issue = nil
            return true
        } catch {
            setIssue(error)
            return false
        }
    }

    private func beginWrite(for target: Target, clearsSubmission: Bool = true) -> Bool {
        guard allowsWrite(), !isReading, !isWriting, services.writeGate.claim(target.scope) else {
            reportBusy()
            return false
        }
        isWriting = true
        issue = nil
        threadOutcome = nil
        draftOutcome = nil
        if clearsSubmission { submission = nil }
        return true
    }

    private func endWrite(for target: Target) {
        services.writeGate.release(target.scope)
        isWriting = false
        applyPendingConnectionChanges()
    }

    /// Persist the checkpoint before sending a mutation so even a process exit leaves the
    /// account/request blocked until the user checks the provider and refreshes.
    private func markBeforeWrite(
        _ record: HostedDraftRecord, for target: Target, recovering drafts: [HostedDraft] = [],
        reply: HostedReplyRecovery? = nil, resolution: HostedResolutionAttempt? = nil
    ) throws {
        var marked = record
        let attempt = reply?.id ?? resolution?.id ?? UUID()
        marked.uncertainty = attempt
        marked.writeGeneration = attempt
        marked.resolutionAttempt = resolution
        recordRecovery(drafts, in: &marked)
        if let reply {
            var copies = marked.replyRecoveries ?? []
            copies.append(reply)
            marked.replyRecoveries = copies
        }
        try saveLocal(marked, for: target)
        reconciledUncertainty = nil
    }

    private func recordRecovery(_ drafts: [HostedDraft], in record: inout HostedDraftRecord) {
        guard !drafts.isEmpty else { return }
        var copies = record.recoveryDrafts ?? []
        for draft in drafts where !copies.contains(where: { sameDraft($0, draft) }) { copies.append(draft) }
        record.recoveryDrafts = copies
    }

    private func finishWrite(
        _ record: HostedDraftRecord, for target: Target, uncertain: Bool = false, keepRecovery: Bool = false
    ) throws {
        var updated = record
        updated.writeGeneration = local.writeGeneration
        if uncertain { updated.uncertainty = local.uncertainty }
        updated.resolutionAttempt = uncertain ? local.resolutionAttempt : nil
        if uncertain || keepRecovery { updated.recoveryDrafts = local.recoveryDrafts }
        try saveLocal(updated, for: target)
    }

    private func restoredAfterRefusal(
        _ record: HostedDraftRecord, for target: Target, error: Error, keepRecovery: Bool = false
    ) {
        do {
            if (error as? HostedReviewError) != .ambiguous {
                try finishWrite(record, for: target, keepRecovery: keepRecovery)
            }
            setIssue(error)
        } catch { setIssue(error) }
    }

    private func isStaleDraftFailure(_ error: Error) -> Bool {
        let review = error as? HostedReviewError
        return review == .revisionChanged || review == .draftsChanged
    }

    private func currentThreadActions(for displayed: HostedThreadActions, in snapshot: HostedReviewSnapshot?)
        -> HostedThreadActions? {
        guard let snapshot, snapshot.request.isOpen, snapshot.request.number == displayed.target.number,
              displayed.target.project == project,
              let current = snapshot.threadActions[displayed.target.displayID], current.target == displayed.target
        else { return nil }
        return current
    }

    private func writeThread(
        _ operation: HostedThreadOperation, on displayed: HostedThreadActions, revision: HostedRevision,
        writeGeneration: UUID?
    ) async -> Bool {
        guard let target, displayed.target.project == target.project, displayed.target.number == target.number,
              beginWrite(for: target, clearsSubmission: false) else { return false }
        defer { endWrite(for: target) }
        do {
            let record = try loadLocal(for: target)
            guard record.uncertainty == nil else {
                setLocal(record)
                issue = .reconcile
                return false
            }
            guard record.writeGeneration == writeGeneration else {
                setLocal(record)
                throw HostedReviewError.threadChanged
            }
            let client = try await verifiedClient(for: target.connection)
            let fresh = try await client.snapshot(in: target.project, number: target.number)
            guard fresh.revision == revision, let actions = currentThreadActions(for: displayed, in: fresh) else {
                throw HostedReviewError.threadChanged
            }
            guard services.connections().contains(target.connection) else { throw HostedReviewError.credentials }
            guard allowsWrite(), !hasUnsettledSummary else { reportBusy(); return false }
            try Task.checkCancellation()

            let recovery: HostedReplyRecovery?
            let resolution: HostedResolutionAttempt?
            let outcome: ThreadOutcome
            switch operation {
            case let .reply(text):
                recovery = HostedReplyRecovery(id: UUID(), target: actions.target, body: text)
                resolution = nil
                outcome = .replyPosted
            case let .setResolved(desired):
                guard actions.resolution == displayed.resolution, actions.canSetResolved(desired) else {
                    throw HostedReviewError.threadChanged
                }
                recovery = nil
                resolution = HostedResolutionAttempt(id: UUID(), target: actions.target, desired: desired)
                outcome = desired ? .resolved : .reopened
            }

            try markBeforeWrite(record, for: target, reply: recovery, resolution: resolution)
            do {
                try await client.mutateThread(operation, on: actions, accountID: target.connection.identity.id)
            } catch {
                // The attempted text is saved when the outcome is uncertain, so the composer can
                // close and let the user refresh and inspect the discussion.
                if (error as? HostedReviewError) == .ambiguous, recovery != nil { threadReply = nil }
                restoredAfterRefusal(record, for: target, error: error)
                if recovery != nil, !needsReconciliation {
                    // A definite refusal leaves this editor current. Other windows still have to refresh.
                    threadReply?.writeGeneration = local.writeGeneration
                }
                return false
            }
            if recovery != nil { threadReply = nil }
            threadOutcome = outcome
            try finishWrite(record, for: target)
            await readAfterWrite(target, with: client)
            return true
        } catch {
            setIssue(error)
            return threadOutcome != nil
        }
    }

    private func editRemoteDraft(
        _ target: Target, snapshot: HostedReviewSnapshot, editing: HostedDraft?, attempted: HostedDraft? = nil,
        operation: (any HostedReviewClient) async throws -> Void
    ) async -> Bool {
        guard beginWrite(for: target) else { return false }
        defer { endWrite(for: target) }
        do {
            let record = try loadLocal(for: target)
            guard record.uncertainty == nil else {
                setLocal(record)
                issue = .reconcile
                return false
            }
            let client = try await verifiedClient(for: target.connection)
            let recovery = attempted.map { [$0] } ?? []
            do {
                let fresh = try await readReview(target, with: client)
                guard fresh.snapshot.revision == snapshot.revision, fresh.snapshot.request.isOpen else {
                    throw HostedReviewError.revisionChanged
                }
                if let editing, !fresh.remoteDrafts.contains(where: { sameDraft($0, editing) }) {
                    throw HostedReviewError.draftsChanged
                }
            } catch {
                if !recovery.isEmpty, isStaleDraftFailure(error) {
                    var retained = record
                    recordRecovery(recovery, in: &retained)
                    try saveLocal(retained, for: target)
                }
                throw error
            }
            try markBeforeWrite(record, for: target, recovering: recovery)
            do { try await operation(client) }
            catch {
                restoredAfterRefusal(record, for: target, error: error, keepRecovery: isStaleDraftFailure(error))
                return false
            }
            draftOutcome = attempted == nil ? .deleted : .saved
            try finishWrite(record, for: target)
            await readAfterWrite(target, with: client)
            return true
        } catch {
            setIssue(error)
            return false
        }
    }

    private func submit(_ plan: Confirmation, to target: Target) async {
        do {
            let record = try loadLocal(for: target)
            guard record.uncertainty == nil else {
                setLocal(record)
                issue = .reconcile
                return
            }
            let confirmedLocal = target.project.provider == .gitHub ? plan.drafts : []
            let actualSummary = plan.approvalOnly && !hasText(record.summary) ? "" : record.summary
            guard plan.writeGeneration == record.writeGeneration, sameText(plan.summary, actualSummary),
                  sameDrafts(confirmedLocal, record.drafts),
                  !plan.approvalOnly || record.retryApproval == plan.revision else {
                setLocal(record)
                throw HostedReviewError.draftsChanged
            }
            let client = try await verifiedClient(for: target.connection)
            let recoveryCopies = target.project.provider == .gitLab ? plan.drafts : []
            try markBeforeWrite(record, for: target, recovering: recoveryCopies)
            let result: HostedSubmission
            do {
                result = try await client.submit(in: target.project, number: target.number, revision: plan.revision,
                                                drafts: plan.drafts, summary: plan.summary, verdict: plan.verdict)
            } catch {
                restoredAfterRefusal(record, for: target, error: error)
                return
            }
            submissionAttempt = local.uncertainty
            submission = result
            var retained = record
            if !result.requiresReconciliation, result.feedbackPublished || result.verdictApplied {
                retained.drafts.removeAll { draft in confirmedLocal.contains(where: { sameDraft($0, draft) }) }
                if !plan.approvalOnly { retained.summary = "" }
            }
            retained.retryApproval = result.canRetryApproval && !result.requiresReconciliation ? plan.revision : nil
            try finishWrite(retained, for: target, uncertain: result.requiresReconciliation)
            await readAfterWrite(target, with: client)
        } catch { setIssue(error) }
    }

    private func readAfterWrite(_ target: Target, with client: any HostedReviewClient) async {
        do {
            let review = try await readReview(target, with: client)
            issue = nil
            apply(review, local: local)
        } catch {
            // The completed write is still known. Disable edits until the provider state is refreshed.
            requiresRefresh = true
            setIssue(error)
        }
    }
}

private func hasText(_ string: String) -> Bool {
    !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

private func sameText(_ lhs: String, _ rhs: String) -> Bool { lhs.utf8.elementsEqual(rhs.utf8) }

private func sameDrafts(_ lhs: [HostedDraft], _ rhs: [HostedDraft]) -> Bool {
    lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { sameDraft($0, $1) }
}

private func sameDraft(_ lhs: HostedDraft, _ rhs: HostedDraft) -> Bool {
    guard lhs.id == rhs.id, sameText(lhs.body, rhs.body), lhs.revision == rhs.revision,
          (lhs.requiresBrowser == true) == (rhs.requiresBrowser == true),
          lhs.anchor == rhs.anchor else { return false }
    return lhs.anchor?.oldPath.map { Data($0.utf8) } == rhs.anchor?.oldPath.map { Data($0.utf8) }
        && lhs.anchor?.newPath.map { Data($0.utf8) } == rhs.anchor?.newPath.map { Data($0.utf8) }
}
