import Foundation
import GitCore

struct GitLabReviewClient: HostedReviewClient {
    let http: HostedHTTPClient

    func identity() async throws -> HostedIdentity {
        let user: User = try await get(["user"])
        guard let id = user.id, id > 0, !user.username.isEmpty else { throw HostedReviewError.invalidResponse }
        return HostedIdentity(id: String(id), username: user.username)
    }

    func openRequests(in project: HostedProject) async throws -> [HostedRequest] {
        let path = try mergeRequests(in: project)
        let requests: [MergeRequest] = try await pages(
            path, query: [URLQueryItem(name: "state", value: "opened")])
        var seen: Set<Int> = []
        return requests.filter { $0.isOpen && seen.insert($0.iid).inserted }.map { $0.summary(in: project) }
    }

    func snapshot(in project: HostedProject, number: Int) async throws -> HostedReviewSnapshot {
        let path = try mergeRequest(in: project, number: number)
        let first = try await request(at: path, number: number)
        let revision = try first.reviewRevision()
        async let files = loadFiles(at: path)
        async let threads: [Discussion] = pages(path + ["discussions"])
        let capabilities = try await capabilities(at: path, request: first)
        let (loadedFiles, loadedThreads) = try await (files, threads)
        let latest = try await request(at: path, number: number)
        guard try latest.reviewRevision() == revision, latest.state == first.state,
              latest.targetBranch == first.targetBranch, latest.sourceBranch == first.sourceBranch else {
            throw HostedReviewError.revisionChanged
        }
        return HostedReviewSnapshot(
            request: latest.summary(in: project), revision: revision, files: loadedFiles,
            discussions: discussions(loadedThreads, revision: revision),
            verdicts: latest.isOpen ? capabilities.verdicts : [],
            filesIncomplete: latest.filesIncomplete(loadedFiles), supportsSummary: capabilities.supportsSummary,
            threadActions: latest.isOpen ? threadActions(loadedThreads, project: project, number: number) : [:])
    }

    func mutateThread(_ operation: HostedThreadOperation, on actions: HostedThreadActions, accountID: String) async throws {
        let scope = actions.target
        let requestPath = try mergeRequest(in: scope.project, number: scope.number)
        guard case let .gitLab(discussionID, rootNoteID) = scope.id, Discussion.validID(discussionID), rootNoteID > 0 else {
            throw HostedReviewError.invalidEndpoint
        }
        let path = requestPath + ["discussions", discussionID]
        switch operation {
        case let .reply(text):
            try validateFeedback(text, canBeEmpty: false)
            guard let reviewer = Int(accountID), reviewer > 0 else { throw HostedReviewError.credentials }
            let payload = try encode(["body": text])
            let response = try await http.dispatchThreadMutation("POST", path: path + ["notes"], body: payload)
            guard response.status == 201, let note = try? decode(Note.self, response.data),
                  note.id > 0, note.id != rootNoteID, note.system == false, note.author.id == reviewer,
                  Feedback.normalizedBody(note.body) == Feedback.normalizedBody(text)
            else { throw HostedReviewError.ambiguous }
        case let .setResolved(desired):
            guard actions.canSetResolved(desired), let resolution = actions.resolution,
                  resolution.gitHubThreadID == nil, let previousNoteIDs = resolution.gitLabResolvableNoteIDs,
                  !previousNoteIDs.isEmpty else { throw HostedReviewError.unsupported }
            let payload = try encode(["resolved": desired])
            let response = try await http.dispatchThreadMutation("PUT", path: path, body: payload)
            guard response.status == 200, let discussion = try? decode(Discussion.self, response.data),
                  discussion.id == discussionID, discussion.individualNote == false,
                  let root = discussion.notes.first, root.id == rootNoteID, root.system == false,
                  let states = discussion.resolvableNoteStates, previousNoteIDs.isSubset(of: states.keys),
                  states.values.allSatisfy({ $0 == desired })
            else { throw HostedReviewError.ambiguous }
        }
    }

    func pendingDrafts(in project: HostedProject, number: Int) async throws -> [HostedDraft] {
        let path = try mergeRequest(in: project, number: number)
        return try await loadDrafts(at: path).map(\.draft)
    }

    func saveDraft(in project: HostedProject, number: Int, draft: HostedDraft,
                   replacing original: HostedDraft?) async throws -> HostedDraft {
        guard draft.id == (original?.id ?? "") else { throw HostedReviewError.draftsChanged }
        guard draft.requiresBrowser != true, original?.requiresBrowser != true else {
            throw HostedReviewError.unsupported
        }
        try validateFeedback(draft.body, canBeEmpty: false)
        let path = try mergeRequest(in: project, number: number)
        if let original { try validateDraftID(original.id) }
        let notePath = path + ["draft_notes"] + (original.map { [$0.id] } ?? [])
        let first = try await request(at: path, number: number)
        let revision = try first.reviewRevision()
        try check(first, revision: draft.revision ?? revision)

        let position: Position?
        if let anchor = draft.anchor {
            guard draft.revision == revision else { throw HostedReviewError.revisionChanged }
            let files = try await loadFiles(at: path)
            let reviewedAnchor = try reviewAnchor(anchor, files: files)
            position = Position(anchor: reviewedAnchor, revision: revision)
        } else {
            position = nil
        }
        try check(await request(at: path, number: number), revision: revision)
        let payload = try encode(DraftPayload(note: draft.body, position: position))
        if let original {
            guard draft.anchor != nil || original.anchor == nil else { throw HostedReviewError.unsupported }
            try await verifyEditableDraft(at: notePath, original: original)
        }
        let response = try await mutate(original == nil ? "POST" : "PUT", at: notePath, body: payload)
        guard let saved = try? decode(DraftNote.self, response.data), saved.id > 0, saved.isSupported,
              original == nil || String(saved.id) == draft.id,
              Feedback.normalizedBody(saved.note) == Feedback.normalizedBody(draft.body),
              anchorsMatch(saved.draft.anchor, position?.anchor),
              saved.draft.revision == position?.revision else {
            throw HostedReviewError.ambiguous
        }
        return saved.draft
    }

    func deleteDraft(in project: HostedProject, number: Int, draft: HostedDraft) async throws {
        guard draft.requiresBrowser != true else { throw HostedReviewError.unsupported }
        try validateDraftID(draft.id)
        let path = try mergeRequest(in: project, number: number) + ["draft_notes", draft.id]
        try await verifyEditableDraft(at: path, original: draft)
        _ = try await mutate("DELETE", at: path)
    }

    func submit(
        in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft],
        summary: String, verdict: HostedVerdict
    ) async throws -> HostedSubmission {
        try validateFeedback(summary, canBeEmpty: true)
        let note = summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : summary
        let hasFeedback = note != nil || !drafts.isEmpty
        if verdict == .comment && !hasFeedback { throw HostedReviewError.unsupported }

        let path = try mergeRequest(in: project, number: number)
        let first = try await request(at: path, number: number)
        try check(first, revision: revision)
        let capability = try await capabilities(at: path, request: first)
        if note != nil && !capability.supportsSummary { throw HostedReviewError.unsupported }
        guard capability.verdicts.contains(verdict) else {
            if verdict == .requestChanges && !capability.supportsRequestChanges { throw HostedReviewError.unsupported }
            throw HostedReviewError.permissionDenied
        }
        let bulkPublish = hasFeedback || verdict == .requestChanges
        let account = bulkPublish ? try await identity() : nil
        let files = drafts.contains { $0.anchor != nil } ? try await loadFiles(at: path) : []
        let existingNotes = bulkPublish ? try await publishedNotes(at: path) : []
        try check(await request(at: path, number: number), revision: revision)
        // GitLab publishes the account's entire pending set. Check it last, immediately before the write.
        let pending = try await loadDrafts(at: path)
        try validatePending(pending, confirmed: drafts, revision: revision, files: files)

        let publication: Publication
        if let account {
            let payload = BulkPayload(note: note, reviewerState: verdict == .requestChanges ? "requested_changes" : nil)
            _ = try await mutate("POST", at: path + ["draft_notes", "bulk_publish"],
                                 body: encode(payload), mayPartiallyPublish: true)
            publication = await reconcilePublication(
                at: path, account: account, existingIDs: Set(existingNotes.map(\.id)), drafts: drafts, summary: note)
        } else {
            publication = Publication(published: false, issue: nil)
        }
        if verdict == .requestChanges, let account {
            return await verifyChangeRequest(
                at: path, number: number, revision: revision, account: account,
                publication: publication)
        }
        if let issue = publication.issue {
            return HostedSubmission(
                feedbackPublished: publication.published, verdictApplied: false, message: issue,
                requiresReconciliation: true)
        }
        if verdict == .approve {
            return try await approve(at: path, number: number, revision: revision, feedback: publication.published)
        }
        return HostedSubmission(feedbackPublished: true, verdictApplied: true)
    }

    private func reconcilePublication(
        at path: [String], account: HostedIdentity, existingIDs: Set<Int>, drafts: [HostedDraft], summary: String?
    ) async -> Publication {
        do {
            let notes = try await publishedNotes(at: path)
            var expected: [Feedback: Int] = [:]
            for draft in drafts {
                expected[Feedback(body: draft.body, anchor: draft.anchor, revision: draft.revision), default: 0] += 1
            }
            if let summary { expected[Feedback(body: summary, anchor: nil, revision: nil), default: 0] += 1 }
            var seen = existingIDs
            var matched = 0
            var unexpected = false
            for note in notes where note.system == false && note.author.id.map(String.init) == account.id {
                guard seen.insert(note.id).inserted else { continue }
                guard note.id > 0,
                      note.position?.isEmpty != false || (note.position?.anchor != nil && note.position?.revision != nil) else {
                    unexpected = true
                    continue
                }
                let item = Feedback(body: note.body, anchor: note.position?.anchor, revision: note.position?.revision)
                if let count = expected[item], count > 0 {
                    expected[item] = count - 1
                    matched += 1
                } else {
                    unexpected = true
                }
            }
            if unexpected {
                return Publication(published: matched > 0, issue: GitLabReviewWording.unexpectedPublication)
            }
            // A 2xx response can remove draft IDs even when creating their published notes failed.
            // Conversely, a newer server can leave a failed draft pending.
            if !drafts.isEmpty {
                let confirmedIDs = Set(drafts.map(\.id))
                let remaining = try await loadDrafts(at: path)
                if remaining.contains(where: { confirmedIDs.contains(String($0.id)) }) {
                    return Publication(published: matched > 0, issue: GitLabReviewWording.draftsRemain)
                }
            }
            let complete = matched == drafts.count + (summary == nil ? 0 : 1)
            return Publication(published: matched > 0, issue: complete ? nil : GitLabReviewWording.publicationUncertain)
        } catch {
            return Publication(published: false, issue: GitLabReviewWording.publicationUncertain)
        }
    }

    private func verifyChangeRequest(
        at path: [String], number: Int, revision: HostedRevision, account: HostedIdentity,
        publication: Publication
    ) async -> HostedSubmission {
        let applied: Bool
        let verdictUncertain: Bool
        let verificationMessage: String?
        do {
            let reviewers: [Reviewer] = try await pages(path + ["reviewers"])
            try check(await request(at: path, number: number), revision: revision)
            applied = reviewers.contains {
                $0.user.id.map(String.init) == account.id && $0.state == "requested_changes"
            }
            verdictUncertain = false
            verificationMessage = applied ? nil : GitLabReviewWording.changeRequestNotApplied
        } catch {
            applied = false
            verdictUncertain = true
            verificationMessage = GitLabReviewWording.changeRequestUncertain
        }
        let messages = [verificationMessage, publication.issue].compactMap { $0 }
        return HostedSubmission(
            feedbackPublished: publication.published, verdictApplied: applied,
            message: messages.isEmpty ? nil : messages.joined(separator: " "),
            requiresReconciliation: verdictUncertain || publication.issue != nil)
    }

    private func approve(
        at path: [String], number: Int, revision: HostedRevision, feedback: Bool
    ) async throws -> HostedSubmission {
        do {
            if feedback { try check(await request(at: path, number: number), revision: revision) }
            let payload = try encode(ApprovalPayload(sha: revision.head))
            let response = try await mutate("POST", at: path + ["approve"], body: payload)
            guard let approval = try? decode(Approval.self, response.data), approval.userHasApproved == true else {
                throw HostedReviewError.ambiguous
            }
            return HostedSubmission(feedbackPublished: feedback, verdictApplied: true)
        } catch {
            guard feedback else { throw error }
            let safeError = error as? HostedReviewError
            let canRetry = safeError == .transport
                ? await approvalRetryAvailable(at: path, number: number, revision: revision)
                : false
            return HostedSubmission(
                feedbackPublished: true, verdictApplied: false,
                message: safeError == .ambiguous ? GitLabReviewWording.approvalUncertain : GitLabReviewWording.feedbackOnly,
                canRetryApproval: canRetry, requiresReconciliation: safeError == .ambiguous)
        }
    }

    private func approvalRetryAvailable(at path: [String], number: Int, revision: HostedRevision) async -> Bool {
        do {
            try check(await request(at: path, number: number), revision: revision)
            let status: Approval? = try await optionalGet(path + ["approvals"])
            return status?.canApprove == true
        } catch {
            return false
        }
    }

    private func capabilities(at path: [String], request: MergeRequest) async throws -> Capabilities {
        guard request.isOpen else { return Capabilities(supportsSummary: false, supportsRequestChanges: false, verdicts: []) }
        async let metadata: Metadata? = optionalGet(["metadata"])
        async let approval: Approval? = optionalGet(path + ["approvals"])
        let (server, approvalStatus) = try await (metadata, approval)
        let supportsSummary = server?.supportsReviewPayload == true
        let supportsRequestChanges = supportsSummary && server?.enterprise == true
        var verdicts: Set<HostedVerdict> = [.comment]
        if approvalStatus?.canApprove == true {
            verdicts.insert(.approve)
        }
        // The change request can be refused separately from approval and may be downgraded by GitLab.
        if supportsRequestChanges && approvalStatus?.userCanApprove == true {
            verdicts.insert(.requestChanges)
        }
        return Capabilities(
            supportsSummary: supportsSummary, supportsRequestChanges: supportsRequestChanges, verdicts: verdicts)
    }

    private func validatePending(
        _ pending: [DraftNote], confirmed: [HostedDraft], revision: HostedRevision, files: [HostedFile]
    ) throws {
        guard pending.count == confirmed.count, Set(confirmed.map(\.id)).count == confirmed.count else {
            throw HostedReviewError.draftsChanged
        }
        let expected = Dictionary(uniqueKeysWithValues: confirmed.map { ($0.id, $0) })
        for item in pending {
            let actual = item.draft
            guard let draft = expected[actual.id], sameDraft(draft, actual) else {
                throw HostedReviewError.draftsChanged
            }
            guard item.isSupported else { throw HostedReviewError.unsupported }
            guard !actual.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw HostedReviewError.unsupported
            }
            if let anchor = actual.anchor {
                guard actual.revision == revision else { throw HostedReviewError.revisionChanged }
                _ = try reviewAnchor(anchor, files: files)
            }
        }
    }

    private func reviewAnchor(_ anchor: HostedLineAnchor, files: [HostedFile]) throws -> HostedLineAnchor {
        guard anchor.oldLine != nil || anchor.newLine != nil else { throw HostedReviewError.revisionChanged }
        guard let file = files.first(where: { file in
            let oldPath = file.oldPath ?? file.newPath
            let newPath = file.newPath ?? file.oldPath
            return samePath(anchor.oldPath ?? anchor.newPath, oldPath)
                && samePath(anchor.newPath ?? anchor.oldPath, newPath)
        }), let diff = file.parsedDiff,
            diff.hunks.contains(where: { hunk in
                hunk.lines.contains {
                    $0.kind != .noNewline && $0.oldNumber == anchor.oldLine && $0.newNumber == anchor.newLine
                }
            }) else { throw HostedReviewError.revisionChanged }
        // GitLab's position uses both path fields, including adds and deletes.
        return HostedLineAnchor(
            oldPath: file.oldPath ?? file.newPath, newPath: file.newPath ?? file.oldPath,
            oldLine: anchor.oldLine, newLine: anchor.newLine)
    }

    private func anchorsMatch(_ lhs: HostedLineAnchor?, _ rhs: HostedLineAnchor?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return samePath(lhs.oldPath, rhs.oldPath) && samePath(lhs.newPath, rhs.newPath)
            && lhs.oldLine == rhs.oldLine && lhs.newLine == rhs.newLine
    }

    private func samePath(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.utf8.elementsEqual(rhs.utf8)
    }

    private func validateFeedback(_ text: String, canBeEmpty: Bool) throws {
        if Self.hasQuickAction(text) || (!canBeEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            throw HostedReviewError.unsupported
        }
    }

    private static func hasQuickAction(_ text: String) -> Bool {
        // Conservatively reject slash commands on any line, including inside Markdown quoting or fences.
        // GitLab removes carriage returns before extracting quick actions.
        let normalized = text.replacingOccurrences(of: "\r", with: "")
        for line in normalized.split(whereSeparator: \.isNewline) {
            let prefix = line.drop(while: { $0.isWhitespace || $0 == ">" })
            if prefix.first == "/", let next = prefix.dropFirst().first,
               next.isASCII && (next.isLetter || next == "_") {
                return true
            }
        }
        return false
    }

    private func verifyEditableDraft(at path: [String], original: HostedDraft) async throws {
        let draft: DraftNote = try await get(path)
        guard draft.isSupported else { throw HostedReviewError.unsupported }
        guard sameDraft(original, draft.draft) else { throw HostedReviewError.draftsChanged }
    }

    private func sameDraft(_ lhs: HostedDraft, _ rhs: HostedDraft) -> Bool {
        lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.body.utf8.elementsEqual(rhs.body.utf8)
            && lhs.revision == rhs.revision && anchorsMatch(lhs.anchor, rhs.anchor)
    }

    private func validateDraftID(_ id: String) throws {
        guard let numeric = Int(id), numeric > 0, String(numeric) == id else {
            throw HostedReviewError.invalidEndpoint
        }
    }

    private func loadFiles(at path: [String]) async throws -> [HostedFile] {
        let diffs: [Diff] = try await pages(path + ["diffs"])
        let files = diffs.map(\.file)
        guard files.allSatisfy({ !$0.displayPath.isEmpty }),
              Set(files.map { Data($0.displayPath.utf8) }).count == files.count else {
            throw HostedReviewError.invalidResponse
        }
        return files
    }

    private func loadDrafts(at path: [String]) async throws -> [DraftNote] {
        let notes: [DraftNote] = try await pages(path + ["draft_notes"])
        guard notes.allSatisfy({ $0.id > 0 }), Set(notes.map(\.id)).count == notes.count else {
            throw HostedReviewError.invalidResponse
        }
        return notes
    }

    private func publishedNotes(at path: [String]) async throws -> [Note] {
        let threads: [Discussion] = try await pages(path + ["discussions"])
        return threads.flatMap(\.notes)
    }

    private func discussions(_ threads: [Discussion], revision: HostedRevision) -> [HostedDiscussion] {
        var seen: Set<Int> = []
        var discussions: [HostedDiscussion] = []
        for thread in threads {
            guard let root = thread.notes.first else { continue }
            let threadID = thread.id ?? String(root.id)
            let anchor = root.position?.anchor
            let rootRevision = root.position?.revision
            let isOutdated = rootRevision.map { $0 != revision } ?? false
            let hasDiffLocation = root.position?.isEmpty == false || root.type == "DiffNote"
                || root.type == "LegacyDiffNote"
            for note in thread.notes where note.system != true && seen.insert(note.id).inserted {
                discussions.append(HostedDiscussion(
                    id: String(note.id), author: note.author.username, body: note.body, anchor: anchor,
                    revision: rootRevision, isOutdated: isOutdated, threadID: threadID, hasDiffLocation: hasDiffLocation))
            }
        }
        return discussions
    }

    private func threadActions(_ threads: [Discussion], project: HostedProject, number: Int)
        -> [String: HostedThreadActions] {
        let threadCounts = Dictionary(threads.compactMap { thread in
            (thread.id ?? thread.notes.first.map { String($0.id) }).map { ($0, 1) }
        }, uniquingKeysWith: +)
        let noteCounts = Dictionary(threads.flatMap(\.notes).map { ($0.id, 1) }, uniquingKeysWith: +)
        return Dictionary(uniqueKeysWithValues: threads.compactMap { thread in
            guard let id = thread.id, Discussion.validID(id), threadCounts[id] == 1,
                  thread.individualNote == false, let root = thread.notes.first,
                  root.id > 0, noteCounts[root.id] == 1, root.system == false else { return nil }
            let resolution = thread.resolvableNoteStates.map { states in
                let isResolved = states.values.allSatisfy { $0 }
                return HostedThreadActions.Resolution(gitHubThreadID: nil, isResolved: isResolved,
                    canResolve: !isResolved, canReopen: isResolved, gitLabResolvableNoteIDs: Set(states.keys))
            }
            return (id, HostedThreadActions(
                target: .init(project: project, number: number, id: .gitLab(discussionID: id, rootNoteID: root.id)),
                resolution: resolution))
        })
    }

    private func mergeRequests(in project: HostedProject) throws -> [String] {
        try http.validateProject(project)
        let parts = project.path.split(separator: "/", omittingEmptySubsequences: false)
        guard project.provider == .gitLab, parts.count >= 2, parts.allSatisfy({
            $0 != "." && $0 != ".." && $0 != "-" && $0.wholeMatch(of: /[a-zA-Z0-9._~-]+/) != nil
        }) else { throw HostedReviewError.invalidEndpoint }
        return ["projects", project.path, "merge_requests"]
    }

    private func mergeRequest(in project: HostedProject, number: Int) throws -> [String] {
        guard number > 0 else { throw HostedReviewError.invalidEndpoint }
        return try mergeRequests(in: project) + [String(number)]
    }

    private func request(at path: [String], number: Int) async throws -> MergeRequest {
        let value: MergeRequest = try await get(path)
        guard value.iid == number else { throw HostedReviewError.invalidResponse }
        return value
    }

    private func check(_ request: MergeRequest, revision: HostedRevision) throws {
        guard request.isOpen else { throw HostedReviewError.unavailable }
        guard try request.reviewRevision() == revision else { throw HostedReviewError.revisionChanged }
    }

    private func get<T: Decodable>(_ path: [String]) async throws -> T {
        let response = try await read(path)
        return try decode(T.self, response.data)
    }

    private func optionalGet<T: Decodable>(_ path: [String]) async throws -> T? {
        do {
            return try await get(path)
        } catch HostedReviewError.unavailable {
            return nil
        } catch HostedReviewError.permissionDenied {
            return nil
        }
    }

    private func pages<T: Decodable>(_ path: [String], query: [URLQueryItem] = []) async throws -> [T] {
        var result: [T] = []
        for page in 1...100 {
            let response = try await read(path, query: query + [
                URLQueryItem(name: "per_page", value: "100"), URLQueryItem(name: "page", value: String(page))
            ])
            let batch = try decode([T].self, response.data)
            result.append(contentsOf: batch)
            guard let next = try nextPage(response) else { return result }
            guard next == page + 1, !batch.isEmpty else { throw HostedReviewError.invalidResponse }
        }
        throw HostedReviewError.responseTooLarge
    }

    private func nextPage(_ response: HostedHTTPResponse) throws -> Int? {
        if let header = response.header("X-Next-Page")?.trimmingCharacters(in: .whitespaces) {
            guard !header.isEmpty else { return nil }
            guard let page = Int(header) else { throw HostedReviewError.invalidResponse }
            return page
        }
        guard let link = response.header("Link") else { return nil }
        for entry in link.split(separator: ",") {
            // Only extract the offset. Build every request against the configured endpoint and the original filters.
            let parts = entry.split(separator: ";")
            guard parts.dropFirst().contains(where: {
                let relation = $0.trimmingCharacters(in: .whitespaces)
                return relation == "rel=\"next\"" || relation == "rel=next"
            }) else { continue }
            guard let path = parts.first?.trimmingCharacters(in: .whitespaces),
                  path.first == "<", path.last == ">",
                  let components = URLComponents(string: String(path.dropFirst().dropLast())),
                  let value = components.queryItems?.first(where: { $0.name == "page" })?.value,
                  let page = Int(value) else { throw HostedReviewError.invalidResponse }
            return page
        }
        return nil
    }

    private func read(_ path: [String], query: [URLQueryItem] = []) async throws -> HostedHTTPResponse {
        do {
            return try await http.request("GET", path: path, query: query)
        } catch let error as HostedHTTPError {
            throw readError(status: error.status)
        }
    }

    private func mutate(
        _ method: String, at path: [String], body: Data? = nil, mayPartiallyPublish: Bool = false
    ) async throws -> HostedHTTPResponse {
        try Task.checkCancellation()
        do {
            return try await http.request(method, path: path, body: body)
        } catch let error as HostedHTTPError {
            switch error.status {
            case 409: throw HostedReviewError.revisionChanged
            case 408, 500...599: throw HostedReviewError.ambiguous
            case 422 where mayPartiallyPublish: throw HostedReviewError.ambiguous
            default: throw readError(status: error.status)
            }
        } catch {
            // The remote might have accepted the mutation before its response was lost.
            throw HostedReviewError.ambiguous
        }
    }

    private func readError(status: Int) -> HostedReviewError {
        switch status {
        case 401: .credentials
        case 403: .permissionDenied
        case 404, 405, 410, 501: .unavailable
        case 429, 500...599: .transport
        default: .invalidResponse
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(T.self, from: data)
        } catch {
            throw HostedReviewError.invalidResponse
        }
    }

    private func encode<T: Encodable>(_ data: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try encoder.encode(data)
    }
}

private enum GitLabReviewWording {
    static let patchTooLarge = "GitLab omitted this diff because it is too large."
    static let patchCollapsed = "GitLab omitted this diff from the review response."
    static let draftsRemain = "Some confirmed GitLab drafts are still pending. Check the merge request in your browser before submitting again."
    static let publicationUncertain = "Gitter could not verify that GitLab published all confirmed feedback. Check the merge request in your browser before submitting again."
    static let unexpectedPublication = "New GitLab feedback differs from the confirmed review. Check the merge request in your browser before submitting again."
    static let changeRequestNotApplied = "GitLab did not record Request changes for your account. Check the merge request in your browser."
    static let changeRequestUncertain = "Gitter could not verify Request changes. Check the merge request in your browser before trying again."
    static let approvalUncertain = "Feedback was published. Gitter could not verify approval. Check the merge request in your browser before trying again."
    static let feedbackOnly = "Feedback was published. GitLab did not record approval for this revision."
}

private extension GitLabReviewClient {
    struct User: Decodable {
        let id: Int?
        let username: String
    }

    struct MergeRequest: Decodable {
        let iid: Int
        let title: String
        let author: User
        let sourceBranch: String
        let targetBranch: String
        let state: String
        let draft: Bool?
        let workInProgress: Bool?
        let sha: String?
        let diffRefs: Refs?
        let changesCount: String?

        var isOpen: Bool { state == "opened" }

        func summary(in project: HostedProject) -> HostedRequest {
            var url = project.baseURL
            for part in project.path.split(separator: "/") { url.append(path: String(part)) }
            url.append(path: "-/merge_requests/\(iid)")
            return HostedRequest(
                number: iid, title: title, author: author.username, sourceBranch: sourceBranch,
                targetBranch: targetBranch, isDraft: draft ?? workInProgress ?? false, isOpen: isOpen, webURL: url)
        }

        func reviewRevision() throws -> HostedRevision {
            guard let sha, let revision = diffRefs?.revision else { throw HostedReviewError.unavailable }
            guard sha == revision.head else { throw HostedReviewError.revisionChanged }
            return revision
        }

        func filesIncomplete(_ files: [HostedFile]) -> Bool {
            if let changesCount {
                if changesCount.hasSuffix("+") { return true }
                if let count = Int(changesCount), count != files.count { return true }
            }
            return files.contains { $0.parsedDiff == nil }
        }
    }

    struct Refs: Decodable {
        let baseSha: String?
        let startSha: String?
        let headSha: String?

        var revision: HostedRevision? { Self.revision(base: baseSha, start: startSha, head: headSha) }

        static func revision(base: String?, start: String?, head: String?) -> HostedRevision? {
            guard let base, let start, let head,
                  [base, start, head].allSatisfy(Self.isObjectID) else { return nil }
            return HostedRevision(base: base, head: head, start: start)
        }

        private static func isObjectID(_ sha: String) -> Bool {
            let bytes = sha.utf8
            return [40, 64].contains(bytes.count) && bytes.allSatisfy {
                (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0)
            } && bytes.contains { $0 != 48 }
        }
    }

    struct Diff: Decodable {
        let oldPath: String
        let newPath: String
        let diff: String?
        let newFile: Bool?
        let deletedFile: Bool?
        let renamedFile: Bool?
        let collapsed: Bool?
        let tooLarge: Bool?

        var file: HostedFile {
            let kind: FileDiffKind
            if newFile == true { kind = .added }
            else if deletedFile == true { kind = .deleted }
            else if renamedFile == true { kind = .renamed }
            else { kind = .modified }
            let omission: String?
            if tooLarge == true { omission = GitLabReviewWording.patchTooLarge }
            else if collapsed == true { omission = GitLabReviewWording.patchCollapsed }
            else { omission = nil }
            return HostedFile(
                oldPath: kind == .added ? nil : oldPath, newPath: kind == .deleted ? nil : newPath,
                kind: kind, patch: omission == nil ? diff : nil, omission: omission)
        }
    }

    struct Discussion: Decodable {
        let id: String?
        let individualNote: Bool?
        let notes: [Note]
        let resolvable: Bool?
        let resolved: Bool?

        var resolvableNoteStates: [Int: Bool]? {
            var states: [Int: Bool] = [:]
            var seen = Set<Int>()
            for note in notes where note.system != true {
                guard note.system == false, note.id > 0, seen.insert(note.id).inserted,
                      let isResolvable = note.resolvable else { return nil }
                if isResolvable {
                    guard let state = note.resolved else { return nil }
                    states[note.id] = state
                } else if note.resolved == true {
                    return nil
                }
            }
            guard !states.isEmpty, resolvable != false else { return nil }
            if let resolved, resolved != states.values.allSatisfy({ $0 }) { return nil }
            return states
        }

        static func validID(_ id: String) -> Bool { id.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil }
    }

    struct Note: Decodable {
        let id: Int
        let author: User
        let body: String
        let system: Bool?
        let resolvable: Bool?
        let resolved: Bool?
        let type: String?
        let position: Position?
    }

    struct Publication {
        let published: Bool
        let issue: String?
    }

    struct Feedback: Hashable {
        let body: Data
        let oldPath: Data?
        let newPath: Data?
        let oldLine: Int?
        let newLine: Int?
        let revision: HostedRevision?

        init(body: String, anchor: HostedLineAnchor?, revision: HostedRevision?) {
            self.body = Self.normalizedBody(body)
            oldPath = anchor?.oldPath.map { Data($0.utf8) }
            newPath = anchor?.newPath.map { Data($0.utf8) }
            oldLine = anchor?.oldLine
            newLine = anchor?.newLine
            self.revision = revision
        }

        static func normalizedBody(_ body: String) -> Data {
            // GitLab removes carriage returns and trailing whitespace when saving notes.
            var bytes = Array(body.utf8.filter { $0 != 13 })
            while let last = bytes.last, last == 32 || (9...12).contains(last) { bytes.removeLast() }
            return Data(bytes)
        }
    }

    struct DraftNote: Decodable {
        let id: Int
        let note: String
        let position: Position?
        let discussionId: String?
        let resolveDiscussion: Bool?
        let commitId: String?

        var draft: HostedDraft {
            HostedDraft(
                id: String(id), body: note, anchor: position?.anchor, revision: position?.revision,
                requiresBrowser: isSupported ? nil : true)
        }

        var isSupported: Bool {
            guard discussionId == nil, resolveDiscussion != true, commitId == nil,
                  !GitLabReviewClient.hasQuickAction(note) else { return false }
            guard let position, !position.isEmpty else { return true }
            return position.anchor != nil && position.revision != nil
        }
    }

    struct Position: Codable {
        let baseSha: String?
        let startSha: String?
        let headSha: String?
        let positionType: String?
        let oldPath: String?
        let newPath: String?
        let oldLine: Int?
        let newLine: Int?
        let lineRange: LineRange?

        struct LineRange: Codable {}

        init(anchor: HostedLineAnchor, revision: HostedRevision) {
            baseSha = revision.base
            startSha = revision.start
            headSha = revision.head
            positionType = "text"
            oldPath = anchor.oldPath
            newPath = anchor.newPath
            oldLine = anchor.oldLine
            newLine = anchor.newLine
            lineRange = nil
        }

        var isEmpty: Bool {
            (positionType == nil || positionType == "text") && lineRange == nil
                && oldPath == nil && newPath == nil && oldLine == nil && newLine == nil
                && baseSha == nil && startSha == nil && headSha == nil
        }

        var anchor: HostedLineAnchor? {
            guard positionType == "text", lineRange == nil, oldLine != nil || newLine != nil,
                  let oldPath, let newPath, !oldPath.isEmpty, !newPath.isEmpty else { return nil }
            return HostedLineAnchor(oldPath: oldPath, newPath: newPath, oldLine: oldLine, newLine: newLine)
        }

        var revision: HostedRevision? { Refs.revision(base: baseSha, start: startSha, head: headSha) }
    }

    struct Metadata: Decodable {
        let version: String
        let enterprise: Bool?

        var supportsReviewPayload: Bool {
            let components = version.split(separator: ".")
            guard components.count >= 2, let major = Int(components[0]), let minor = Int(components[1]) else {
                return false
            }
            return major > 19 || major == 19 && minor >= 2
        }
    }

    struct Approval: Decodable {
        let userCanApprove: Bool?
        let userHasApproved: Bool?
        let requirePasswordToApprove: Bool?

        var canApprove: Bool { userCanApprove == true && requirePasswordToApprove != true }
    }

    struct Reviewer: Decodable {
        let user: User
        let state: String
    }

    struct Capabilities {
        let supportsSummary: Bool
        let supportsRequestChanges: Bool
        let verdicts: Set<HostedVerdict>
    }

    struct DraftPayload: Encodable {
        let note: String
        let position: Position?
    }

    struct BulkPayload: Encodable {
        let note: String?
        let reviewerState: String?
    }

    struct ApprovalPayload: Encodable {
        let sha: String
    }
}
