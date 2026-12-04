import AppKit
import GitCore
import SwiftUI

struct HostedReviewView: View {
    @Environment(RepositoryStore.self) private var store
    @State private var disclosure = WorkingCopyReviewDisclosure()
    @State private var railSelection: Data?
    @State private var draftEditor: HostedDraftEditor.Context?
    @State private var reanchoring: HostedDraft?
    @State private var deletion: HostedDraft?
    @State private var expandedFeedback: Set<HostedReviewDiffRow> = []
    @State private var isWide = false
    @State private var compactPane = HostedReviewPane.diff
    @State private var compactDiffActivation = UUID()
    @State private var lastExplicitPane = HostedReviewPane.diff
    @State private var refusedDiffSwitch = false
    @State private var recoveryNavigation: UUID?
    @State private var paneFocus = HostedReviewPaneFocus()
    @FocusedValue(\.hostedReviewPane) private var focusedPane
    @FocusState private var headerLinkFocused: Bool
    @FocusState private var selectorFocus: HostedReviewPane?
    @FocusState private var headingFocus: HostedReviewPane?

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
        .onChange(of: session.snapshot?.revision) {
            reanchoring = nil
            expandedFeedback.removeAll()
        }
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
            List(selection: $railSelection) {
                ReviewTreeRows(nodes: tree.roots, disclosure: $disclosure) { node, id in
                    let cues = session.inlineFeedback.files[id]?.cues
                    let kind = kinds[id]
                    let details = cues.map(HostedReviewWording.fileFeedbackDetails) ?? ""
                    let path = WorktreeWording.displayPath(String(decoding: id, as: UTF8.self))
                    Button { activateFile(id) } label: {
                        HStack(alignment: .top, spacing: 4) {
                            if let kind { ChangeBadge(kind: Self.changeKind(kind)) }
                            fileLeafLabel(node.name, cues: cues)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.leading, 11)
                        .signatureSelection(session.selectedPath == id)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(details.isEmpty ? path : path + "\n" + details)
                    .accessibilityLabel(path)
                    .accessibilityValue([kind.map(HostedReviewWording.changeLabel), details.isEmpty ? nil : details]
                        .compactMap { $0 }.joined(separator: ", "))
                }
                if tree.roots.isEmpty {
                    Text(HostedReviewWording.noFiles).foregroundStyle(.secondary).selectionDisabled()
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(HostedReviewWording.files)
            .onKeyPress(.return) {
                guard let railSelection, railSelection.indices.allSatisfy({ index in
                    railSelection[index] != 47 || disclosure.expanded.contains(Data(railSelection[..<index]))
                }) else { return .ignored }
                activateFile(railSelection)
                return .handled
            }
        }
        .onChange(of: tree.folderIDs, initial: true) { disclosure.update(tree, selection: session.selectedPath) }
        .onChange(of: session.selectedPath, initial: true) {
            railSelection = session.selectedPath
            disclosure.update(tree, selection: session.selectedPath)
        }
    }

    private func activateFile(_ id: Data) {
        guard session.snapshot?.files.contains(where: { Data($0.displayPath.utf8) == id }) == true,
              activateDiff() else { return }
        railSelection = id
        session.selectPath(id)
    }

    @ViewBuilder private func fileLeafLabel(_ name: String, cues: HostedReviewInlineFeedback.Cues?) -> some View {
        let filename = Text(verbatim: WorktreeWording.displayPath(name))
            .lineLimit(1)
            .truncationMode(.middle)
        if let cues, !cues.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    filename.fixedSize(horizontal: true, vertical: false)
                    fileCues(cues)
                }
                VStack(alignment: .leading, spacing: 2) {
                    filename
                    fileCues(cues)
                }
            }
        } else {
            filename
        }
    }

    private func fileCues(_ cues: HostedReviewInlineFeedback.Cues) -> some View {
        HStack(spacing: 3) {
            if cues.unresolved > 0 { cue(cues.unresolved, icon: "exclamationmark.bubble") }
            if cues.unknown > 0 { cue(cues.unknown, icon: "questionmark.bubble") }
            if cues.drafts > 0 { cue(cues.drafts, icon: "pencil") }
        }
        .font(.caption2.monospacedDigit())
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func cue(_ count: Int, icon: String) -> some View {
        HStack(spacing: 1) {
            Image(systemName: icon)
            Text(count, format: .number)
        }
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
                    draftActions: draftActions, isPaneVisible: isWide || compactPane == .review,
                    recoveryNavigation: recoveryNavigation)
            }
            .frame(width: isWide ? 310 : nil)
        }
    }

    private func pane<Content: View>(_ pane: HostedReviewPane, @ViewBuilder content: () -> Content) -> some View {
        let visible = isWide || compactPane == pane
        return VStack(alignment: .leading, spacing: 0) {
            if isWide {
                Text(pane.title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .focusable()
                    .focused($headingFocus, equals: pane)
                    .accessibilityAddTraits(.isHeader)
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
            if pane == .diff { compactDiffActivation = UUID() }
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
                    .focusable()
                    .focused($headerLinkFocused)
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
            requestResults
        }
        .padding(12)
    }

    @ViewBuilder private var requestResults: some View {
        let submission = session.presentedSubmission
        let draft = session.draftOutcome
        let thread = session.threadOutcome
        let uncertain = session.needsReconciliation && !session.isWriting
        let hasRecovery = !session.isWriting && HostedReviewRecoveryView.isAvailable(for: session)
        if submission != nil || thread != nil || draft != nil || uncertain || hasRecovery {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    if uncertain {
                        Label(HostedReviewWording.writeUnconfirmed, systemImage: "exclamationmark.triangle")
                    } else if let submission, let attention = HostedReviewWording.submissionAttention(submission) {
                        Label(attention, systemImage: "info.circle")
                    }
                    if submission?.feedbackPublished == true {
                        Label(HostedReviewWording.feedbackPublished, systemImage: "checkmark.circle")
                    }
                    if submission?.verdictApplied == true {
                        Label(HostedReviewWording.verdictApplied, systemImage: "checkmark.circle")
                    }
                    if let draft {
                        Label(draft == .saved ? HostedReviewWording.draftSaved : HostedReviewWording.draftDeleted,
                              systemImage: "checkmark.circle")
                    }
                    if let thread {
                        Label(HostedReviewWording.threadOutcome(thread), systemImage: "checkmark.circle")
                    }
                }
                Spacer(minLength: 0)
                if hasRecovery {
                    Button(HostedReviewWording.reviewRecovery) {
                        guard !session.hasUnsettledSummary, choosePane(.review) else { return }
                        selectorFocus = nil
                        recoveryNavigation = UUID()
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(session.hasUnsettledSummary)
                }
            }
            .font(.callout)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: .rect(cornerRadius: 6))
        }
    }

    @ViewBuilder private func fileDetail(_ snapshot: HostedReviewSnapshot) -> some View {
        if let file = session.selectedFile, let project = session.project, let connection = session.connection {
            let identity = HostedReviewDiffIdentity(
                scope: .init(project: project, accountID: connection.identity.id, number: snapshot.request.number),
                revision: snapshot.revision, oldPath: file.oldPath.map { Data($0.utf8) },
                newPath: file.newPath.map { Data($0.utf8) })
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(verbatim: WorktreeWording.displayPath(file.displayPath))
                            .font(.headline)
                            .textSelection(.enabled)
                        Text(HostedReviewWording.changeLabel(file.kind)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .top], 10)
                    .padding(.bottom, reanchoring == nil ? 10 : 4)
                    .signatureSelection(true)
                    if reanchoring != nil {
                        HStack {
                            Text(HostedReviewWording.reanchorInstruction).font(.callout)
                            Spacer()
                            Button(HostedReviewWording.cancel) { reanchoring = nil }
                        }
                        .padding([.horizontal, .bottom], 10)
                    }
                }
                Divider()
                let path = Data(file.displayPath.utf8)
                HostedReviewDiffView(file: file, identity: identity, requestURL: snapshot.request.webURL,
                    isActive: { isWide || compactPane == .diff },
                    compactActivation: compactDiffActivation, canRestoreFocus: canRestoreDiffFocus,
                    firstResponder: { paneFocus.firstResponder },
                    uniqueFile: snapshot.files.lazy.filter { Data($0.displayPath.utf8) == path }.prefix(2).count == 1,
                    lineComments: { commentActions($0, in: file) },
                    rows: session.inlineFeedback.files[path]?.rows ?? [:], session: session, draftActions: draftActions,
                    expanded: $expandedFeedback, focusFallback: focusDiffHeading)
                    .id(path)
                    .id(identity.scope)
            }
        } else {
            ContentUnavailableView(HostedReviewWording.chooseFile, systemImage: "doc.text.magnifyingglass")
        }
    }

    private func focusDiffHeading() {
        if isWide { headingFocus = .diff }
        else { selectorFocus = .diff }
    }

    private func canRestoreDiffFocus(allowing temporaryResponder: NSResponder?) -> Bool {
        guard !headerLinkFocused, !session.hasUnsettledSummary, paneFocus.responderPane != .review else { return false }
        if let temporaryResponder { return paneFocus.firstResponder === temporaryResponder }
        guard focusedPane != .review, selectorFocus != .review, headingFocus != .review else { return false }
        return paneFocus.responderPane == .diff || focusedPane == .diff || headingFocus == .diff
            || selectorFocus == .diff || paneFocus.firstResponder == nil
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
            move: { if activateDiff() { reanchoring = $0 } }, remove: { deletion = $0 })
    }

    private func resetFeedback() {
        reanchoring = nil
        deletion = nil
        recoveryNavigation = nil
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

    var firstResponder: NSResponder? { diff?.window?.firstResponder }

    var responderPane: HostedReviewPane? {
        guard let frame = responderFrame else { return nil }
        if let diff, diff.convert(diff.bounds, to: nil).contains(frame) { return .diff }
        if let review, review.convert(review.bounds, to: nil).contains(frame) { return .review }
        return nil
    }

    private var responderFrame: CGRect? {
        guard let responder = firstResponder as? NSView,
              !responder.isHiddenOrHasHiddenAncestor else { return nil }
        var focusRegion = responder.enclosingScrollView ?? responder
        // A text view keeps first responder when its scroll view clips out of Review.
        // Use the enclosing viewport to find the pane that owns it.
        while focusRegion.visibleRect.isEmpty, let enclosing = focusRegion.enclosingScrollView {
            focusRegion = enclosing
        }
        let frame = focusRegion.convert(focusRegion.visibleRect, to: nil)
        return frame.isEmpty ? nil : frame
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

struct HostedReviewDiffIdentity: Hashable {
    let scope: HostedDraftScope
    let revision: HostedRevision
    let oldPath: Data?
    let newPath: Data?
}

struct HostedReviewDiffRow: Hashable {
    let file: HostedReviewDiffIdentity
    let oldLine: Int?
    let newLine: Int?

    init?(file: HostedReviewDiffIdentity, line: DiffLine) {
        guard line.kind != .noNewline, line.oldNumber != nil || line.newNumber != nil else { return nil }
        self.file = file
        oldLine = line.oldNumber
        newLine = line.newNumber
    }

    func resolve(in diff: FileDiff, file: HostedReviewDiffIdentity) -> DiffLine? {
        guard self.file == file else { return nil }
        let matches = diff.hunks.lazy.flatMap(\.lines).filter {
            $0.kind != .noNewline && $0.oldNumber == oldLine && $0.newNumber == newLine
        }.prefix(2)
        return matches.count == 1 ? matches.first : nil
    }
}

struct HostedReviewDiffControl: Hashable {
    enum Action: Hashable {
        case comment, feedback, reply(String), resolution(String, Bool), discussionLink(String)
        case editDraft(String), deleteDraft(String), draftLink(String)
    }

    let row: HostedReviewDiffRow
    let action: Action
}

struct HostedReviewDiffRowFocus {
    let row: HostedReviewDiffRow
    let focus: FocusState<HostedReviewDiffControl?>.Binding
    let requested: HostedReviewDiffControl?
    let mayTakeFocus: () -> Bool
    let setVisible: (Bool) -> Void
}

extension View {
    @ViewBuilder func hostedDiffFocus(_ action: HostedReviewDiffControl.Action, in context: HostedReviewDiffRowFocus?,
                                      enabled: Bool = true) -> some View {
        if let context {
            let control = HostedReviewDiffControl(row: context.row, action: action)
            let restore = enabled && context.requested == control
            self.focusable(enabled)
                .focused(context.focus, equals: control)
                .task(id: restore) {
                    if restore {
                        // Let the newly visible pane register its keyboard targets first.
                        await Task.yield()
                        guard !Task.isCancelled, context.mayTakeFocus() else { return }
                        context.focus.wrappedValue = control
                    }
                }
        } else {
            self
        }
    }
}

private struct HostedReviewDiffView: View {
    let file: HostedFile
    let identity: HostedReviewDiffIdentity
    let requestURL: URL
    let isActive: () -> Bool
    let compactActivation: UUID
    let canRestoreFocus: (NSResponder?) -> Bool
    let firstResponder: () -> NSResponder?
    let uniqueFile: Bool
    let lineComments: (DiffLine) -> [DiffLineCommentAction]
    let rows: [DiffLine.ID: HostedReviewInlineFeedback.Row]
    let session: HostedReviewSession
    let draftActions: HostedReviewDraftActions
    @Binding var expanded: Set<HostedReviewDiffRow>
    let focusFallback: () -> Void

    @State private var colours: DiffSyntax.Colours = [:]
    @State private var bookmarks = Bookmarks()
    @State private var requestedFocus: FocusRequest?
    @FocusState private var controlFocus: HostedReviewDiffControl?

    private enum ScrollTarget { case top }

    private enum FocusRequest: Equatable {
        case control(HostedReviewDiffControl, explicit: Bool)
        case heading(explicit: Bool)
    }

    private struct RestoreState: Equatable {
        let visible: Bool
        let activation: UUID
        let busy: Bool
        let uniqueFile: Bool
        let identity: HostedReviewDiffIdentity
        let diff: FileDiff?
        let rows: [DiffLine.ID: HostedReviewInlineFeedback.Row]
    }

    private var isBusy: Bool { session.isReading || session.isWriting }

    // Scrolling only updates bookkeeping. It does not publish a change to the diff view.
    private final class Bookmarks {
        var visibleLines: [DiffLine.ID: HostedReviewDiffRow] = [:]
        var visible: HostedReviewDiffRow?
        var control: HostedReviewDiffControl?
        weak var temporaryResponder: NSResponder?
        var needsTop = false
    }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if let diff = file.parsedDiff, !diff.hunks.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            Color.clear.frame(height: 0).id(ScrollTarget.top).accessibilityHidden(true)
                            ForEach(diff.hunks) { hunk in
                                DiffHunkView(file: diff, hunk: hunk, canStage: false, canCopy: false, tokens: colours[diff.id],
                                    selection: .constant(DiffLineSelection()), lineComments: lineComments, hostedFeedback: feedback(for:),
                                    hostedRowFocus: rowFocus(for:))
                            }
                        }
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: file.omission ?? HostedReviewWording.patchUnavailable)
                        Link(HostedReviewWording.openInBrowser, destination: requestURL)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .onChange(of: RestoreState(visible: isActive(), activation: compactActivation, busy: isBusy,
                uniqueFile: uniqueFile, identity: identity, diff: file.parsedDiff, rows: rows)) { old, current in
                guard !current.busy else {
                    requestedFocus = nil
                    return
                }
                let explicit = old.activation != current.activation
                if case .heading = requestedFocus, current.visible, !explicit { return }
                let pending = requestedFocus != nil
                requestedFocus = nil
                let wantsControl = explicit || (old.visible && (old.busy || pending || controlFocus != nil))
                restoreBookmark(using: proxy, restoreControl: wantsControl, explicit: explicit)
            }
        }
        .onChange(of: controlFocus) { previous, control in
            guard isActive() else { return }
            if let control {
                bookmarks.control = control
                bookmarks.temporaryResponder = nil
                requestedFocus = nil
            } else if isBusy, let previous, !controlRemainsAvailable(previous) {
                // AppKit can move focus to a rail control when the focused button disappears.
                bookmarks.temporaryResponder = firstResponder()
            } else {
                bookmarks.control = nil
                bookmarks.temporaryResponder = nil
            }
        }
        .task(id: requestedFocus) {
            guard case .heading(let explicit) = requestedFocus else { return }
            await Task.yield()
            guard !Task.isCancelled, requestedFocus == .heading(explicit: explicit), isActive(), !isBusy else { return }
            if explicit || mayRestorePassiveFocus() { focusFallback() }
            bookmarks.temporaryResponder = nil
            requestedFocus = nil
        }
        .task(id: file.parsedDiff) {
            guard let diff = file.parsedDiff else { return }
            let tokens = await DiffSyntax.reviewColours(for: [diff])
            if !Task.isCancelled { colours = tokens }
        }
    }

    private func rowFocus(for line: DiffLine) -> HostedReviewDiffRowFocus? {
        guard uniqueFile, let row = HostedReviewDiffRow(file: identity, line: line) else { return nil }
        let expected = requestedFocus
        let control: HostedReviewDiffControl?
        if case .control(let target, _) = expected, isActive(), !isBusy { control = target }
        else { control = nil }
        return HostedReviewDiffRowFocus(row: row, focus: $controlFocus, requested: control,
            mayTakeFocus: {
                guard case .control(_, let explicit) = expected, requestedFocus == expected,
                      isActive(), !isBusy else { return false }
                return explicit || mayRestorePassiveFocus()
            },
            setVisible: { visibilityChanged(row: row, line: line.id, visible: $0) })
    }

    private func visibilityChanged(row: HostedReviewDiffRow, line: DiffLine.ID, visible: Bool) {
        if visible { bookmarks.visibleLines[line] = row }
        else if bookmarks.visibleLines[line] == row { bookmarks.visibleLines[line] = nil }
        guard isActive(), !bookmarks.needsTop, let top = bookmarks.visibleLines.keys.min(), let first = bookmarks.visibleLines[top] else { return }
        bookmarks.visible = first
    }

    private func restoreBookmark(using proxy: ScrollViewProxy, restoreControl: Bool, explicit: Bool) {
        let visible = isActive()
        let control = bookmarks.control
        let wantsFocus = visible && restoreControl && (explicit || mayRestorePassiveFocus())
        guard let row = control?.row ?? bookmarks.visible, !bookmarks.needsTop,
              uniqueFile, let diff = file.parsedDiff, let line = row.resolve(in: diff, file: identity) else {
            guard control != nil || bookmarks.visible != nil || bookmarks.needsTop else { return }
            bookmarks.control = nil
            bookmarks.visible = nil
            bookmarks.visibleLines.removeAll()
            bookmarks.needsTop = !visible
            if visible { proxy.scrollTo(ScrollTarget.top, anchor: .top) }
            if wantsFocus, control != nil { requestedFocus = .heading(explicit: explicit) }
            return
        }
        if let control, !canRestoreControl(control.action, on: line) {
            bookmarks.control = nil
            if wantsFocus { requestedFocus = .heading(explicit: explicit) }
        } else if let control, wantsFocus, controlFocus != control {
            requestedFocus = .control(control, explicit: explicit)
        }
        if visible {
            proxy.scrollTo(line.id, anchor: .top)
            if restoreControl && !wantsFocus { bookmarks.control = nil }
        }
    }

    private func mayRestorePassiveFocus() -> Bool {
        canRestoreFocus(bookmarks.temporaryResponder)
    }

    private func controlRemainsAvailable(_ control: HostedReviewDiffControl) -> Bool {
        guard session.canNavigate, uniqueFile, let diff = file.parsedDiff,
              let line = control.row.resolve(in: diff, file: identity) else { return false }
        return canRestoreControl(control.action, on: line)
    }

    private func canRestoreControl(_ action: HostedReviewDiffControl.Action, on line: DiffLine) -> Bool {
        if action == .comment { return !lineComments(line).isEmpty }
        guard let row = rows[line.id] else { return false }
        if action == .feedback { return true }
        guard let location = HostedReviewDiffRow(file: identity, line: line), expanded.contains(location) else { return false }
        return row.threads.contains { thread in
            HostedDiscussionCard.Controls(thread: thread, session: session, browserURL: draftActions.browserURL)
                .canFocus(action, threadID: thread.id)
        } || row.drafts.contains { draftActions.canFocus(action, draft: $0) }
    }

    private func feedback(for line: DiffLine) -> HostedReviewLineFeedback? {
        guard let row = rows[line.id], let location = HostedReviewDiffRow(file: identity, line: line) else { return nil }
        return HostedReviewLineFeedback(row: row, session: session, actions: draftActions,
            isExpanded: expanded.contains(location), toggle: {
                requestedFocus = nil
                if expanded.contains(location) { expanded.remove(location) }
                else { expanded.insert(location) }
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

    func cards(focus: HostedReviewDiffRowFocus?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(row.threads) { thread in
                HostedDiscussionCard(thread: thread, session: session, browserURL: actions.browserURL, rowFocus: focus)
            }
            ForEach(row.drafts) { draft in HostedSavedDraftCard(draft: draft, actions: actions, rowFocus: focus) }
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
