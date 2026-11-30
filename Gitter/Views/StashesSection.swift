import GitCore
import SwiftUI

/// The sidebar's "Stashes" section, under the branches: one row per entry, newest first, with
/// its message, the branch it was made on and when. Clicking a row shows the entry read-only
/// in the detail pane (`StashDetailView`); right-clicking offers Apply and Keep Stash and a
/// visibility action. Hidden entries have their own collapsed disclosure.
///
/// N1: it lists the newest five (`SidebarLayout.stashLimit`), then "Show All 8 Stashes" — "Show
/// Fewer Stashes" once Show All is on (`showsAllStashes`, per window, never saved). The selected
/// entry stays on screen when it is older. While the filter narrows the sidebar it lists every
/// entry whose title or branch matches, past the limit, or "No matches". It folds from its header.
///
/// Gitter's own records — the copies a discard files first — carry `arrow.uturn.backward`
/// (they are there to bring something back) instead of the tray a user's stash has.
struct StashesSection: View {
    /// The filter's rows, computed once by `SidebarView`.
    let rows: SidebarFilter.Rows

    @Environment(RepositoryStore.self) private var store

    var body: some View {
        if rows.showsStashes {
            let list = store.stashList(rows)
            Section(isExpanded: SidebarSectionHeader.expansion(.stashes, store: store)) {
                ForEach(list.rows, id: \.index) { stash in
                    rowWithMenu(stash)
                }
                if rows.stashesHaveNoMatches { SidebarNoMatchesRow() }
                if let toggle = list.toggle {
                    Button(toggle) { store.showsAllStashes.toggle() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                if let revealed = store.revealedSidebarStash(rows) { rowWithMenu(revealed) }
                if !rows.hiddenStashes.isEmpty { hiddenStashes }
            } header: {
                SidebarSectionHeader(section: .stashes)
            }
        }
    }

    private var hiddenStashes: some View {
        let counts = Dictionary(rows.hiddenStashes.map { ($0.sha, 1) }, uniquingKeysWith: +)
        let canChangeVisibility = store.canSetStashVisibility
        return DisclosureGroup(StashWording.hiddenStashes(count: rows.hiddenStashes.count)) {
            ForEach(rows.hiddenStashes, id: \.index) { stash in
                HStack(spacing: 4) {
                    rowWithMenu(stash)
                    if canChangeVisibility {
                        let title = StashWording.visibilityAction(hidden: true, count: counts[stash.sha, default: 1])
                        Button(title, systemImage: "eye") { store.setStashHidden(false, sha: stash.sha) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .accessibilityLabel(title)
                            .help(title)
                    }
                }
            }
        }
    }

    private func rowWithMenu(_ stash: Stash) -> some View {
        row(stash).contextMenu { StashMenu(stash: stash) }
    }

    static func symbol(for kind: StashKind) -> String {
        switch kind {
        case .user: "tray.and.arrow.down"
        case .discarded: "arrow.uturn.backward"
        }
    }

    private func row(_ stash: Stash) -> some View {
        Button {
            store.selectFromSidebar(.stash(stash.sha))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: Self.symbol(for: stash.kind))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(StashWording.title(stash))
                        .fontWeight(store.selection == .stash(stash.sha) ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(Self.caption(stash))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .helpIfPresent(stash.kind == .discarded ? StashWording.discardedRowHelp : nil)
    }

    /// "main · 5 minutes ago"; the date alone for an entry with no branch in its subject.
    static func caption(_ stash: Stash) -> String {
        let when = stash.date.formatted(.relative(presentation: .named))
        guard let branch = stash.branch else { return when }
        return "\(branch) · \(when)"
    }
}

/// A stash entry’s menu shows a separate reason for keeping Drop disabled.
struct StashMenu: View {
    let stash: Stash

    @Environment(RepositoryStore.self) private var store

    var body: some View {
        let reason = store.stashActionBlockedReason

        MenuReasons(reasons: [reason])

        Button(StashWording.applyButton) { store.applyStash(stash) }
            .disabled(reason != nil)

        Divider()

        Button(StashWording.dropButton) {}
            .disabled(true)
        Text(StashWording.dropDisabled)

        Divider()

        if store.canSetStashVisibility {
            let hidden = store.hiddenStashSHAs.contains(stash.sha)
            let count = store.stashes.count { $0.sha == stash.sha }
            Button(StashWording.visibilityAction(hidden: hidden, count: count)) {
                store.setStashHidden(!hidden, sha: stash.sha)
            }
        }

        Button("Copy SHA") { Clipboard.copy(stash.sha) }
    }
}
