import AppKit
import GitCore
import SwiftUI

struct HostedReviewView: View {
    @Environment(RepositoryStore.self) private var store
    @State private var disclosure = WorkingCopyReviewDisclosure()
    @State private var draftEditor: HostedDraftEditor.Context?
    @State private var reanchoring: HostedDraft?
    @State private var deletion: HostedDraft?
    @State private var expandedFeedback: Set<HostedReviewInlineFeedback.RowID> = []
    @State private var isWide = false
    @State private var compactPane = HostedReviewPane.diff
    @State private var lastExplicitPane = HostedReviewPane.diff
    @State private var refusedDiffSwitch = false
    @State private var paneFocus = HostedReviewPaneFocus()
    @FocusedValue(\.hostedReviewPane) private var focusedPane
    @FocusState private var selectorFocus: HostedReviewPane?

    let session: HostedReviewSession
    let bannerHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            if let issue = session.presentedIssue {
                HStack {
                    Label(HostedReviewWording.issue(issue, provider: session.project?.provider), systemImage: "exclamationmark.circle")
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
                sidebar.frame(minWidth: 210, idealWidth: 248, maxWidth: 360).layoutPriority(-1)
                content.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
            .disabled(!session.canNavigate)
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
                .disabled(!session.canChangeTarget)
                .help(HostedReviewWording.refresh)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(HostedReviewWording.done) { store.leaveHostedReview() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(!session.canChangeTarget)
            }
        }
        .sheet(item: $draftEditor, onDismiss: {
            session.isDraftEditorOpen = false
            session.connectionsChanged()
        }) { context in
            HostedDraftEditor(session: session, context: context) { reanchoring = nil }
        }
        // The composer owns dismissal so unsent text always goes through its discard prompt.
        .sheet(item: Binding(get: { session.threadReply }, set: { _ in })) { context in
            HostedThreadReplySheet(session: session, context: context)
        }
        .sheet(item: Binding(
            get: { session.confirmation },
            set: { if $0 == nil { session.cancelSubmission() } }
        )) { confirmation in
            HostedReviewConfirmationView(
                confirmation: confirmation, post: { session.confirmSubmission(confirmation) }, cancel: session.cancelSubmission)
        }
        .sheet(item: Binding(
            get: { session.requestLink },
            set: { if $0 == nil { session.cancelRequestLink() } }
        )) { link in
            HostedReviewRequestLinkSheet(project: link.project,
                submit: { session.submitRequestLink($0, presented: link) },
                cancel: { session.cancelRequestLink(link) })
        }
        .alert(HostedReviewWording.deletePrompt, isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { draft in
            Button(HostedReviewWording.deleteDraft, role: .destructive) {
                Task { await session.deleteDraft(draft) }
            }
            Button(HostedReviewWording.cancel, role: .cancel) {}
        } message: { draft in
            Text(verbatim: HostedReviewWording.location(draft.anchor))
        }
        .onChange(of: session.project) {
            resetFeedback()
            disclosure = WorkingCopyReviewDisclosure()
        }
        .onChange(of: session.connection) { resetFeedback() }
        .onChange(of: session.number) {
            resetFeedback()
            disclosure = WorkingCopyReviewDisclosure()
        }
        .onChange(of: session.snapshot?.revision) { expandedFeedback.removeAll() }
        .onChange(of: session.hasUnsettledSummary) {
            if !session.hasUnsettledSummary { refusedDiffSwitch = false }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                contextRow(HostedReviewWording.project,
                    value: session.project?.path ?? HostedReviewWording.chooseProject,
                    details: session.project.map(HostedReviewWording.projectLabel),
                    choices: session.projects,
                    selection: Binding(get: { session.project }, set: { if let project = $0 { session.selectProject(project) } }),
                    choiceLabel: HostedReviewWording.projectLabel)
                contextRow(HostedReviewWording.account,
                    value: session.connection.map(HostedReviewWording.accountContext) ?? HostedReviewWording.chooseAccount,
                    details: session.connection.map(HostedReviewWording.accountLabel),
                    choices: session.connections,
                    selection: Binding(get: { session.connection }, set: { if let connection = $0 { session.selectConnection(connection) } }),
                    choiceLabel: HostedReviewWording.accountLabel)
                if session.project != nil && session.connection != nil {
                    Button(action: session.beginRequestLink) {
                        Label(HostedReviewWording.openRequestLink, systemImage: "link")
                    }
                    .disabled(!session.canOpenRequestLink)
                } else if session.projects.isEmpty || (session.project != nil && session.connections.isEmpty) {
                    SettingsLink { Text(HostedReviewWording.openSettings) }
                }
            }
            .controlSize(.small)
            .disabled(!session.canChangeTarget)
            .padding(12)
            Divider()
            requestList.disabled(!session.canChangeTarget)
            Divider()
            if let snapshot = session.snapshot {
                fileList(snapshot)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    sidebarHeading(HostedReviewWording.files)
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func contextRow<Choice: Hashable>(
        _ title: String, value: String, details: String?, choices: [Choice],
        selection: Binding<Choice?>, choiceLabel: @escaping (Choice) -> String
    ) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(details == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(details ?? value)
                    .accessibilityLabel(details ?? value)
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)
            if choices.count > 1 || (choices.count == 1 && selection.wrappedValue == nil) {
                Menu(HostedReviewWording.change) {
                    Picker(title, selection: selection) {
                        if selection.wrappedValue == nil {
                            Text(verbatim: value).tag(nil as Choice?).disabled(true)
                        }
                        ForEach(choices, id: \.self) { choice in
                            Text(verbatim: choiceLabel(choice)).tag(Optional(choice))
                        }
                    }
                    .pickerStyle(.inline)
                }
                .fixedSize()
                .accessibilityLabel(HostedReviewWording.changeContext(title))
            }
        }
    }

    private var requestList: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarHeading(HostedReviewWording.requests,
                           count: session.hasLoadedRequests || !session.requests.isEmpty ? session.requests.count : nil)
            if let provider = session.project?.provider, !session.requests.isEmpty {
                List(selection: Binding(
                    get: { session.number }, set: { if let number = $0 { session.selectRequest(number) } }
                )) {
                    ForEach(session.requests) { request in requestRow(request, provider: provider).tag(request.number) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .frame(height: CGFloat(min(session.requests.count, 3)) * 39 + 8)
                .accessibilityLabel(HostedReviewWording.requests)
            } else if session.hasLoadedRequests {
                Text(HostedReviewWording.noOpenRequests)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            } else if session.isReading {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(HostedReviewWording.loading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        }
    }

    private func requestRow(_ request: HostedRequest, provider: HostedProvider) -> some View {
        let attribution = HostedReviewWording.requestAttribution(request, provider: provider)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: request.title).font(.callout)
            Text(verbatim: attribution).font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .help(HostedReviewWording.requestLabel(request, provider: provider))
        .accessibilityElement(children: .combine)
    }

    private func fileList(_ snapshot: HostedReviewSnapshot) -> some View {
        let tree = WorkingCopyReviewTree(paths: snapshot.files.map(\.displayPath))
        let kinds = Dictionary(snapshot.files.map { (Data($0.displayPath.utf8), $0.kind) }, uniquingKeysWith: { first, _ in first })
        return VStack(alignment: .leading, spacing: 0) {
            sidebarHeading(HostedReviewWording.files, count: kinds.count)
            List(selection: Binding(get: { session.selectedPath }, set: { path in
                if path == nil || activateDiff() { session.selectPath(path) }
            })) {
                ReviewTreeRows(nodes: tree.roots, disclosure: $disclosure) { node, id in
                    HStack(spacing: 6) {
                        if let kind = kinds[id] {
                            ChangeBadge(kind: Self.changeKind(kind))
                                .accessibilityLabel(HostedReviewWording.changeLabel(kind))
                        }
                        Text(verbatim: WorktreeWording.displayPath(node.name))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let feedback = session.inlineFeedback.files[id] {
                            Spacer(minLength: 0)
                            Label {
                                Text(feedback.count, format: .number).monospacedDigit()
                            } icon: {
                                Image(systemName: "text.bubble")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .accessibilityLabel(HostedReviewWording.inlineFeedbackDetails(
                                threads: feedback.threadCount, drafts: feedback.draftCount))
                        }
                    }
                    .help(WorktreeWording.displayPath(String(decoding: id, as: UTF8.self)))
                    .accessibilityElement(children: .combine)
                }
                if tree.roots.isEmpty {
                    Text(HostedReviewWording.noFiles).foregroundStyle(.secondary).selectionDisabled()
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(HostedReviewWording.files)
        }
        .onChange(of: tree.folderIDs, initial: true) { disclosure.update(tree, selection: session.selectedPath) }
        .onChange(of: session.selectedPath) { disclosure.update(tree, selection: session.selectedPath) }
    }

    private static func changeKind(_ kind: FileDiffKind) -> ChangeKind {
        switch kind {
        case .added: .added
        case .copied: .copied
        case .deleted: .deleted
        case .modified: .modified
        case .renamed: .renamed
        }
    }

    private func sidebarHeading(_ text: String, count: Int? = nil) -> some View {
        HStack {
            Text(text).font(.headline)
            Spacer(minLength: 8)
            if let count { Text(count, format: .number).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var content: some View {
        if let snapshot = session.snapshot {
            VStack(alignment: .leading, spacing: 0) {
                requestHeader(snapshot)
                Divider()
                if !isWide { paneSelector }
                if refusedDiffSwitch && session.hasUnsettledSummary {
                    Text(HostedReviewWording.finishSummaryBeforeDiff)
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                centerPanes(snapshot)
            }
            .onGeometryChange(for: Bool.self) { $0.size.width >= 720 } action: { wide in
                if !wide {
                    let pane = paneFocus.responderPane ?? focusedPane
                    compactPane = session.hasUnsettledSummary ? .review : (pane ?? lastExplicitPane)
                    if let pane, pane != compactPane { selectorFocus = compactPane }
                } else {
                    selectorFocus = nil
                }
                isWide = wide
            }
        } else if session.needsReconciliation || !session.replyRecoveries.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HostedReviewThreadResults(session: session, browserURL: browserURL)
                    if !session.needsReconciliation, let browserURL {
                        Link(HostedReviewWording.openInBrowser, destination: browserURL)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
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

    private var paneSelector: some View {
        HStack(spacing: 0) {
            paneButton(.diff)
            paneButton(.review)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func paneButton(_ pane: HostedReviewPane) -> some View {
        Button(pane.title) { choosePane(pane) }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle)
            .background {
                if compactPane == pane {
                    RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.2))
                }
            }
            .accessibilityAddTraits(compactPane == pane ? .isSelected : [])
            .focusable()
            .focused($selectorFocus, equals: pane)
            .onKeyPress(.leftArrow) {
                choosePane(.diff)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                choosePane(.review)
                return .handled
            }
    }

    private func centerPanes(_ snapshot: HostedReviewSnapshot) -> some View {
        let layout = isWide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(ZStackLayout(alignment: .topLeading))
        return layout {
            pane(.diff) {
                fileDetail(snapshot)
            }
            Divider().frame(width: isWide ? 1 : 0).opacity(isWide ? 1 : 0)
            pane(.review) {
                HostedReviewFeedbackView(session: session, snapshot: snapshot, feedback: session.inlineFeedback,
                    draftActions: draftActions, isPaneVisible: isWide || compactPane == .review)
            }
            .frame(width: isWide ? 310 : nil)
        }
    }

    private func pane<Content: View>(_ pane: HostedReviewPane, @ViewBuilder content: () -> Content) -> some View {
        let visible = isWide || compactPane == pane
        return VStack(alignment: .leading, spacing: 0) {
            if isWide {
                sidebarHeading(pane.title)
                Divider()
            }
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            HostedReviewPaneProbe(pane: pane, focus: paneFocus)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .focusedValue(\.hostedReviewPane, pane)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .disabled(!visible)
        .accessibilityHidden(!visible)
    }

    @discardableResult
    private func activateDiff() -> Bool { choosePane(.diff) }

    @discardableResult
    private func choosePane(_ pane: HostedReviewPane) -> Bool {
        guard session.canNavigate else { return false }
        if pane == .diff, !isWide, session.hasUnsettledSummary {
            refusedDiffSwitch = true
            AccessibilityNotification.Announcement(HostedReviewWording.finishSummaryBeforeDiff).post()
            return false
        }
        lastExplicitPane = pane
        if !isWide, compactPane != pane {
            compactPane = pane
            selectorFocus = pane
        }
        return true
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
                    let path = Data(file.displayPath.utf8)
                    HostedReviewDiffView(diff: diff, lineComments: { commentActions($0, in: file) },
                        rows: session.inlineFeedback.files[path]?.rows ?? [:], session: session, draftActions: draftActions,
                        expanded: $expandedFeedback)
                        .id(FileRevision(path: path, revision: snapshot.revision))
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

    private var draftActions: HostedReviewDraftActions {
        HostedReviewDraftActions(canEdit: session.canEdit, browserURL: browserURL, edit: editDraft,
            move: { reanchoring = $0 }, remove: { deletion = $0 })
    }

    private func resetFeedback() {
        reanchoring = nil
        deletion = nil
        expandedFeedback.removeAll()
        compactPane = .diff
        lastExplicitPane = .diff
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

    private func commentActions(_ line: DiffLine, in file: HostedFile) -> [DiffLineCommentAction] {
        guard session.canEdit, line.kind != .noNewline, let number = line.newNumber ?? line.oldNumber else { return [] }
        let anchor = HostedLineAnchor(oldPath: file.oldPath, newPath: file.newPath,
            oldLine: line.oldNumber, newLine: line.newNumber)
        return [DiffLineCommentAction(title: HostedReviewWording.lineLabel(number, old: line.newNumber == nil)) {
            openDraftEditor(reanchoring, anchor: anchor)
        }]
    }
}

enum HostedReviewPane: Hashable {
    case diff, review

    var title: String {
        switch self {
        case .diff: HostedReviewWording.diffPane
        case .review: HostedReviewWording.reviewPane
        }
    }
}

private extension FocusedValues {
    @Entry var hostedReviewPane: HostedReviewPane?
}

/// The native summary editor and other AppKit controls can hold first responder outside SwiftUI's focus system.
@MainActor
final class HostedReviewPaneFocus {
    weak var diff: NSView?
    weak var review: NSView?

    var responderPane: HostedReviewPane? {
        guard let window = diff?.window, let responder = window.firstResponder as? NSView,
              !responder.isHiddenOrHasHiddenAncestor else { return nil }
        var focusRegion = responder.enclosingScrollView ?? responder
        // A text view keeps first responder when its scroll view clips out of Review.
        // Use the enclosing viewport to find the pane that owns it.
        while focusRegion.visibleRect.isEmpty, let enclosing = focusRegion.enclosingScrollView {
            focusRegion = enclosing
        }
        let responderFrame = focusRegion.convert(focusRegion.visibleRect, to: nil)
        guard !responderFrame.isEmpty else { return nil }
        if let diff, diff.convert(diff.bounds, to: nil).contains(responderFrame) { return .diff }
        if let review, review.convert(review.bounds, to: nil).contains(responderFrame) { return .review }
        return nil
    }
}

private struct HostedReviewPaneProbe: NSViewRepresentable {
    let pane: HostedReviewPane
    let focus: HostedReviewPaneFocus

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        switch pane {
        case .diff: focus.diff = view
        case .review: focus.review = view
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private struct HostedReviewRequestLinkSheet: View {
    let project: HostedProject
    let submit: (String) -> Bool
    let cancel: () -> Void

    @State private var input = ""
    @State private var showsValidation = false
    @FocusState private var fieldFocused: Bool

    private var trimmedInput: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(HostedReviewWording.requestLinkTitle)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 6) {
                Text(HostedReviewWording.requestLink)
                    .accessibilityHidden(true)
                TextField(HostedReviewWording.requestLink, text: $input, prompt: Text(verbatim: "https://"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    .onSubmit(openLink)
                    .onChange(of: input) { showsValidation = false }
                Text(verbatim: HostedReviewWording.requestLinkHint(project))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if showsValidation {
                    Label(HostedReviewWording.invalidRequestURL, systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(HostedReviewWording.cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(HostedReviewWording.open, action: openLink)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedInput.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .defaultFocus($fieldFocused, true)
    }

    private func openLink() {
        guard !trimmedInput.isEmpty else { return }
        if !submit(trimmedInput) {
            showsValidation = true
            fieldFocused = true
        }
    }
}

private struct HostedReviewDiffView: View {
    let diff: FileDiff
    let lineComments: (DiffLine) -> [DiffLineCommentAction]
    let rows: [DiffLine.ID: HostedReviewInlineFeedback.Row]
    let session: HostedReviewSession
    let draftActions: HostedReviewDraftActions
    @Binding var expanded: Set<HostedReviewInlineFeedback.RowID>

    @State private var colours: DiffSyntax.Colours = [:]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(diff.hunks) { hunk in
                    DiffHunkView(file: diff, hunk: hunk, canStage: false, canCopy: false, tokens: colours[diff.id],
                        selection: .constant(DiffLineSelection()), lineComments: lineComments, hostedFeedback: feedback(for:))
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: diff) {
            let tokens = await DiffSyntax.reviewColours(for: [diff])
            if !Task.isCancelled { colours = tokens }
        }
    }

    private func feedback(for line: DiffLine) -> HostedReviewLineFeedback? {
        guard let row = rows[line.id] else { return nil }
        return HostedReviewLineFeedback(row: row, session: session, actions: draftActions,
            isExpanded: expanded.contains(row.id), toggle: {
                if expanded.contains(row.id) { expanded.remove(row.id) }
                else { expanded.insert(row.id) }
            })
    }
}

@MainActor
struct HostedReviewLineFeedback {
    let row: HostedReviewInlineFeedback.Row
    let session: HostedReviewSession
    let actions: HostedReviewDraftActions
    let isExpanded: Bool
    let toggle: () -> Void

    private var title: String {
        HostedReviewWording.inlineFeedbackLabel(isExpanded: isExpanded, oldLine: row.id.oldLine, newLine: row.id.newLine)
    }

    private var details: String {
        HostedReviewWording.inlineFeedbackDetails(threads: row.threads.count, drafts: row.drafts.count)
    }

    var marker: some View {
        Button(action: toggle) {
            HStack(spacing: 3) {
                Image(systemName: isExpanded ? "text.bubble.fill" : "text.bubble")
                Text(row.count, format: .number).monospacedDigit()
            }
            .font(.caption.weight(.medium))
            .fixedSize()
            .padding(.horizontal, 4)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .help(details)
        .accessibilityLabel(title)
        .accessibilityValue(details)
    }

    var cards: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(row.threads) { thread in
                HostedDiscussionCard(thread: thread, session: session, browserURL: actions.browserURL)
            }
            ForEach(row.drafts) { draft in HostedSavedDraftCard(draft: draft, actions: actions) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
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
