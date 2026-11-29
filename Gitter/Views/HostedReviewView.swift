import GitCore
import SwiftUI

struct HostedReviewView: View {
    @Environment(RepositoryStore.self) private var store
    @State private var requestURL = ""
    @State private var disclosure = WorkingCopyReviewDisclosure()
    @State private var draftEditor: HostedDraftEditor.Context?
    @State private var reanchoring: HostedDraft?

    let session: HostedReviewSession
    let bannerHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            if let issue = session.issue {
                HStack {
                    Label(issueText(issue), systemImage: "exclamationmark.circle")
                    Spacer(minLength: 8)
                    if HostedReviewWording.offersSettings(for: issue) {
                        SettingsLink { Text(HostedReviewWording.openSettings) }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary)
            }
            HSplitView {
                sidebar.frame(minWidth: 210, idealWidth: 260).layoutPriority(-1)
                content.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
            .disabled(session.isWriting || session.confirmation != nil)
        }
        .padding(.top, bannerHeight)
        .navigationTitle(HostedReviewWording.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.refreshHostedReview()
                } label: {
                    Label(HostedReviewWording.refresh, systemImage: "arrow.clockwise")
                }
                .disabled(session.isWriting || session.confirmation != nil || draftEditor != nil)
                .help(HostedReviewWording.refresh)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(HostedReviewWording.done) { store.leaveHostedReview() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(session.isWriting || session.confirmation != nil || draftEditor != nil)
            }
        }
        .sheet(item: $draftEditor, onDismiss: {
            session.isDraftEditorOpen = false
            session.connectionsChanged()
        }) { context in
            HostedDraftEditor(session: session, context: context) { reanchoring = nil }
        }
        .sheet(item: Binding(
            get: { session.confirmation },
            set: { if $0 == nil { session.cancelSubmission() } }
        )) { confirmation in
            HostedReviewConfirmationView(
                confirmation: confirmation, post: { session.confirmSubmission(confirmation) }, cancel: session.cancelSubmission)
        }
        .onChange(of: session.project) { requestURL = ""; reanchoring = nil; disclosure = WorkingCopyReviewDisclosure() }
        .onChange(of: session.connection) { reanchoring = nil }
        .onChange(of: session.number) { reanchoring = nil; disclosure = WorkingCopyReviewDisclosure() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                if !session.projects.isEmpty {
                    Picker(HostedReviewWording.project, selection: Binding(
                        get: { session.project }, set: { if let project = $0 { session.selectProject(project) } }
                    )) {
                        Text(HostedReviewWording.chooseProject).tag(nil as HostedProject?)
                        ForEach(session.projects, id: \.self) { project in
                            Text(verbatim: HostedReviewWording.projectLabel(project)).tag(Optional(project))
                        }
                    }
                }
                if !session.connections.isEmpty {
                    Picker(HostedReviewWording.account, selection: Binding(
                        get: { session.connection }, set: { if let connection = $0 { session.selectConnection(connection) } }
                    )) {
                        Text(HostedReviewWording.chooseAccount).tag(nil as HostedConnection?)
                        ForEach(session.connections, id: \.self) { connection in
                            Text(verbatim: HostedReviewWording.accountLabel(connection)).tag(Optional(connection))
                        }
                    }
                }
                if session.project == nil || session.connection == nil {
                    SettingsLink { Text(HostedReviewWording.openSettings) }
                } else {
                    HStack {
                        TextField(HostedReviewWording.pasteURL, text: $requestURL)
                            .onSubmit(openRequestLink)
                        Button(HostedReviewWording.openRequest, action: openRequestLink)
                            .disabled(requestURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            if let snapshot = session.snapshot {
                VSplitView {
                    requestList.frame(minHeight: 125, idealHeight: 170)
                    fileList(snapshot).frame(minHeight: 150, maxHeight: .infinity)
                }
            } else {
                requestList
            }
        }
    }

    private var requestList: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarHeading(HostedReviewWording.requests)
            List(selection: Binding(
                get: { session.number }, set: { if let number = $0 { session.selectRequest(number) } }
            )) {
                if let provider = session.project?.provider {
                    ForEach(session.requests) { request in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: HostedReviewWording.requestLabel(request, provider: provider))
                            Text(verbatim: request.author).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(request.number)
                    }
                }
                if session.requests.isEmpty, session.connection != nil, !session.isReading {
                    Text(HostedReviewWording.noOpenRequests).foregroundStyle(.secondary).selectionDisabled()
                }
            }
            .listStyle(.inset)
            .accessibilityLabel(HostedReviewWording.requests)
        }
    }

    private func fileList(_ snapshot: HostedReviewSnapshot) -> some View {
        let tree = WorkingCopyReviewTree(paths: snapshot.files.map(\.displayPath))
        return VStack(alignment: .leading, spacing: 0) {
            sidebarHeading(HostedReviewWording.files)
            List(selection: Binding(get: { session.selectedPath }, set: session.selectPath)) {
                ReviewTreeRows(nodes: tree.roots, disclosure: $disclosure) { node, _ in
                    Label(WorktreeWording.displayPath(node.name), systemImage: "doc")
                }
                if tree.roots.isEmpty {
                    Text(HostedReviewWording.noFiles).foregroundStyle(.secondary).selectionDisabled()
                }
            }
            .listStyle(.inset)
            .accessibilityLabel(HostedReviewWording.files)
        }
        .onChange(of: tree.folderIDs, initial: true) { disclosure.update(tree, selection: session.selectedPath) }
        .onChange(of: session.selectedPath) { disclosure.update(tree, selection: session.selectedPath) }
    }

    private func sidebarHeading(_ text: String) -> some View {
        Text(text).font(.headline).padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        if let snapshot = session.snapshot {
            VStack(alignment: .leading, spacing: 0) {
                requestHeader(snapshot)
                Divider()
                HSplitView {
                    fileDetail(snapshot).frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
                    HostedReviewFeedbackView(session: session, snapshot: snapshot, browserURL: browserURL,
                        editDraft: editDraft, moveDraft: { reanchoring = $0 })
                        .frame(minWidth: 270, idealWidth: 310, maxHeight: .infinity)
                        .layoutPriority(-1)
                }
            }
        } else {
            VStack(spacing: 10) {
                if session.isReading {
                    ProgressView(HostedReviewWording.loading)
                } else {
                    if session.connection != nil && session.number == nil {
                        ContentUnavailableView(HostedReviewWording.chooseRequest, systemImage: "text.bubble")
                    }
                    if let browserURL { Link(HostedReviewWording.openInBrowser, destination: browserURL) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func requestHeader(_ snapshot: HostedReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if let provider = session.project?.provider {
                    Text(verbatim: HostedReviewWording.requestLabel(snapshot.request, provider: provider))
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                }
                Spacer()
                Link(HostedReviewWording.openInBrowser, destination: snapshot.request.webURL)
            }
            HStack(spacing: 8) {
                Text(verbatim: snapshot.request.author)
                Text(verbatim: "\(snapshot.request.sourceBranch) → \(snapshot.request.targetBranch)")
                if snapshot.request.isDraft { Text(HostedReviewWording.draft) }
                if !snapshot.request.isOpen { Text(HostedReviewWording.closed) }
                if session.isReading { ProgressView().controlSize(.small).accessibilityLabel(HostedReviewWording.loading) }
                if session.isWriting { ProgressView().controlSize(.small).accessibilityLabel(HostedReviewWording.saving) }
            }
            .foregroundStyle(.secondary)
            .font(.callout)
            HostedReviewRevisionView(revision: snapshot.revision)
            if snapshot.filesIncomplete {
                Label(HostedReviewWording.incompleteFiles, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    @ViewBuilder private func fileDetail(_ snapshot: HostedReviewSnapshot) -> some View {
        if let file = session.selectedFile {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(verbatim: WorktreeWording.displayPath(file.displayPath))
                            .font(.headline)
                            .textSelection(.enabled)
                        Text(HostedReviewWording.changeLabel(file.kind)).foregroundStyle(.secondary)
                    }
                    if reanchoring != nil {
                        HStack {
                            Text(HostedReviewWording.reanchorInstruction).font(.callout)
                            Spacer()
                            Button(HostedReviewWording.cancel) { reanchoring = nil }
                        }
                    }
                }
                .padding(10)
                Divider()
                if let diff = file.parsedDiff, !diff.hunks.isEmpty {
                    HostedReviewDiffView(diff: diff, lineComments: commentActions)
                        .id(FileRevision(path: Data(file.displayPath.utf8), revision: snapshot.revision))
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: file.omission ?? HostedReviewWording.patchUnavailable)
                        Link(HostedReviewWording.openInBrowser, destination: snapshot.request.webURL)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        } else {
            ContentUnavailableView(HostedReviewWording.chooseFile, systemImage: "doc.text.magnifyingglass")
        }
    }

    private struct FileRevision: Hashable {
        let path: Data
        let revision: HostedRevision
    }

    private var browserURL: URL? {
        if let request = session.snapshot?.request ?? session.requests.first(where: { $0.number == session.number }) {
            return request.webURL
        }
        guard let project = session.project, let number = session.number else { return nil }
        let path = project.path.split(separator: "/").map(String.init)
        let route = project.provider == .gitHub ? ["pull"] : ["-", "merge_requests"]
        return (path + route + [String(number)]).reduce(project.baseURL) { $0.appendingPathComponent($1) }
    }

    private func openRequestLink() {
        guard !requestURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        session.openRequest(url: requestURL)
    }

    private func editDraft(_ draft: HostedDraft?) {
        reanchoring = nil
        openDraftEditor(draft, anchor: draft?.anchor)
    }

    private func openDraftEditor(_ draft: HostedDraft?, anchor: HostedLineAnchor?) {
        guard session.canEdit, !session.isDraftEditorOpen,
              let project = session.project, let connection = session.connection, let number = session.number,
              let revision = session.snapshot?.revision else { return }
        session.isDraftEditorOpen = true
        draftEditor = .init(project: project, connection: connection, number: number, revision: revision, draft: draft, anchor: anchor)
    }

    private func commentActions(_ line: DiffLine) -> [DiffLineCommentAction] {
        guard session.canEdit else { return [] }
        let old = session.anchor(for: line, side: .old)
        let new = session.anchor(for: line, side: .new)
        let sides = [(old == new && new != nil ? nil : old, line.oldNumber, true), (new, line.newNumber, false)]
        return sides.compactMap { anchor, number, old in
            guard let anchor, let number else { return nil }
            return DiffLineCommentAction(title: HostedReviewWording.lineLabel(number, old: old)) {
                openDraftEditor(reanchoring, anchor: anchor)
            }
        }
    }

    private func issueText(_ issue: HostedReviewSession.Issue) -> String {
        switch issue {
        case .noProject: HostedReviewWording.noProject
        case .noConnection: HostedReviewWording.noConnection
        case .invalidRequestURL: HostedReviewWording.invalidRequestURL
        case let .review(error):
            error == .unsupported && session.project?.provider == .gitLab
                ? HostedReviewWording.gitLabUnsupported : HostedReviewWording.error(error)
        case let .http(status): HostedReviewWording.error(HostedHTTPError(status: status))
        case .draftStorage: HostedReviewWording.draftStorage
        case .busy: HostedReviewWording.reviewBusy
        case .invalidDraft: HostedReviewWording.invalidDraft
        case .draftEditorOpen: HostedReviewWording.draftEditorOpen
        case .reconcile: HostedReviewWording.inspectOutcome
        }
    }
}

private struct HostedReviewDiffView: View {
    let diff: FileDiff
    let lineComments: (DiffLine) -> [DiffLineCommentAction]
    @State private var colours: DiffSyntax.Colours = [:]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(diff.hunks) { hunk in
                    DiffHunkView(file: diff, hunk: hunk, canStage: false, canCopy: false, tokens: colours[diff.id],
                        selection: .constant(DiffLineSelection()), lineComments: lineComments)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: diff) {
            let tokens = await DiffSyntax.reviewColours(for: [diff])
            if !Task.isCancelled { colours = tokens }
        }
    }
}

struct HostedReviewRevisionView: View {
    let revision: HostedRevision
    var expanded = false

    var body: some View {
        if expanded {
            values
        } else {
            DisclosureGroup(HostedReviewWording.revision + " · " + revision.head.prefix(12)) {
                values
            }
            .font(.caption.monospaced())
        }
    }

    private var values: some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(HostedReviewWording.base, value: revision.base)
            LabeledContent(HostedReviewWording.head, value: revision.head)
            if let start = revision.start { LabeledContent(HostedReviewWording.start, value: start) }
        }
        .font(.caption.monospaced())
        .textSelection(.enabled)
    }
}
