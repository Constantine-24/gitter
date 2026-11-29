import GitCore
import SwiftUI

struct WorkingCopyReviewView: View {
    let bannerHeight: CGFloat

    @Environment(RepositoryStore.self) private var store
    @State private var disclosure = WorkingCopyReviewDisclosure()
    @FocusState private var treeFocused: Bool

    var body: some View {
        if let review = store.workingCopyReview {
            HSplitView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(WorkingCopyReviewWording.changedFiles)
                        .font(.headline)
                        .padding(10)
                    Divider()
                    List(selection: Binding(get: { review.selectedID }, set: { id in
                        if let id { store.selectWorkingCopyReviewFile(id) }
                    })) {
                        ReviewTreeRows(nodes: review.tree.roots, disclosure: $disclosure) { node, id in
                            if let file = review.tree.file(id: id) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: WorktreeWording.displayPath(node.name))
                                    let layers = [file.staged.map { WorkingCopyReviewWording.summary($0, staged: true) },
                                                  file.unstaged.map { WorkingCopyReviewWording.summary($0, staged: false) }]
                                    Text(verbatim: layers.compactMap { $0 }.joined(separator: "  /  "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                    .focused($treeFocused)
                    .onAppear { treeFocused = true }
                    .simultaneousGesture(TapGesture().onEnded { treeFocused = true })
                    .accessibilityLabel(WorkingCopyReviewWording.changedFiles)
                }
                .frame(minWidth: 240, idealWidth: 260)
                .layoutPriority(-1)
                detail(review)
                    .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.top, bannerHeight)
            .navigationTitle(WorkingCopyReviewWording.reviewChanges)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(WorkingCopyReviewWording.done) { store.endWorkingCopyReview() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .onChange(of: review.tree.folderIDs, initial: true) { updateDisclosure(review) }
            .onChange(of: review.selectedID) { updateDisclosure(review) }
        }
    }

    private func updateDisclosure(_ review: WorkingCopyReviewState) {
        disclosure.update(review.tree, selection: review.selectedID)
    }

    @ViewBuilder
    private func detail(_ review: WorkingCopyReviewState) -> some View {
        if let error = review.filesError {
            failure(error)
        } else if let id = review.selectedID, let file = review.tree.file(id: id) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(verbatim: WorktreeWording.displayPath(file.path))
                        .font(.headline)
                        .textSelection(.enabled)
                    if review.isLoadingFiles {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(WorkingCopyReviewWording.loading)
                    }
                }
                .padding(10)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let staged = file.staged {
                            layer(staged, staged: true, phase: review.staged, syntax: review.stagedSyntax)
                        }
                        if let unstaged = file.unstaged {
                            layer(unstaged, staged: false, phase: review.unstaged, syntax: review.unstagedSyntax)
                        }
                    }
                }
                .id(id)
                .background(Color(nsColor: .textBackgroundColor))
            }
        } else if review.isLoadingFiles {
            ProgressView(WorkingCopyReviewWording.loading)
        } else {
            ContentUnavailableView(
                review.tree.roots.isEmpty ? WorkingCopyReviewWording.empty : WorkingCopyReviewWording.choose,
                systemImage: "doc.text.magnifyingglass")
        }
    }

    @ViewBuilder
    private func layer(
        _ status: FileStatus, staged: Bool, phase: WorkingCopyReviewLayer,
        syntax: DiffSyntax.Colours
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(WorkingCopyReviewWording.summary(status, staged: staged))
                .font(.subheadline.weight(.semibold))
            if let source = WorkingCopyReviewWording.source(status, staged: staged) {
                Text(verbatim: source).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .headerRow(background: .quaternary)
        if let special = WorkingCopyReviewWording.special(status, staged: staged) {
            message(special)
        } else {
            switch phase {
            case .absent: EmptyView()
            case .loading: ProgressView(WorkingCopyReviewWording.loading).controlSize(.small).padding(8)
            case let .failed(error): failure(error)
            case let .loaded(diffs):
                if diffs.isEmpty { message(WorkingCopyReviewWording.noText) }
                ForEach(diffs) { diff in
                    if diff.isBinary {
                        message(WorkingCopyReviewWording.binary)
                    } else if diff.hunks.isEmpty {
                        message(WorkingCopyReviewWording.noText)
                    } else {
                        ForEach(diff.hunks) { hunk in
                            DiffHunkView(file: diff, hunk: hunk, canStage: false, canCopy: false,
                                         tokens: syntax[diff.id], selection: .constant(DiffLineSelection()))
                        }
                    }
                }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(.secondary).padding(8)
    }

    private func failure(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: error).textSelection(.enabled)
            Button(WorkingCopyReviewWording.retry) { store.retryWorkingCopyReview() }
        }
        .padding(8)
    }
}

struct ReviewTreeRows<FileRow: View>: View {
    let nodes: [WorkingCopyReviewNode]
    @Binding var disclosure: WorkingCopyReviewDisclosure
    @ViewBuilder let fileRow: (WorkingCopyReviewNode, Data) -> FileRow

    var body: some View {
        ForEach(nodes) { node in
            switch node.id {
            case let .folder(id):
                DisclosureGroup(isExpanded: Binding(get: { disclosure.expanded.contains(id) }, set: { expanded in
                    if expanded { disclosure.expanded.insert(id) } else { disclosure.expanded.remove(id) }
                })) {
                    ReviewTreeRows(nodes: node.children ?? [], disclosure: $disclosure, fileRow: fileRow)
                } label: {
                    Label(WorktreeWording.displayPath(node.name), systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(WorktreeWording.displayPath(String(decoding: id, as: UTF8.self)))
                        .selectionDisabled()
                }
            case let .file(id):
                fileRow(node, id).tag(id)
            }
        }
    }
}
