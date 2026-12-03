import Foundation
import GitCore

/// Feedback for one loaded revision and its saved drafts. Off-diff entries stay available in the review pane.
struct HostedReviewInlineFeedback {
    struct Thread: Identifiable, Equatable {
        let root: HostedDiscussion
        let notes: [HostedDiscussion]
        let actions: HostedThreadActions?
        var id: String { root.threadID }
    }

    struct RowID: Hashable {
        let path: Data
        let oldLine: Int?
        let newLine: Int?
    }

    struct Row: Equatable {
        let id: RowID
        fileprivate(set) var threads: [Thread] = []
        fileprivate(set) var drafts: [HostedDraft] = []
        var count: Int { threads.count + drafts.count }
    }

    struct File {
        fileprivate(set) var rows: [DiffLine.ID: Row] = [:]
        fileprivate(set) var threadCount = 0
        fileprivate(set) var cues = Cues()
        var draftCount: Int { cues.drafts }
        var count: Int { threadCount + draftCount }
    }

    struct Cues {
        fileprivate(set) var unresolved = 0
        fileprivate(set) var unknown = 0
        fileprivate(set) var drafts = 0
        var isEmpty: Bool { unresolved == 0 && unknown == 0 && drafts == 0 }
    }

    private(set) var files: [Data: File] = [:]
    private(set) var requestThreads: [Thread] = []
    private(set) var unavailableThreads: [Thread] = []
    private(set) var requestDrafts: [HostedDraft] = []
    private(set) var unavailableDrafts: [HostedDraft] = []

    init() {}

    init(snapshot: HostedReviewSnapshot, drafts: [HostedDraft], provider: HostedProvider) {
        let threads = Self.threads(in: snapshot)
        let publishedLocations = threads.map { thread -> Location? in
            let root = thread.root
            guard root.hasDiffLocation, !root.isOutdated, root.revision == snapshot.revision else { return nil }
            return root.anchor.flatMap(Location.init(anchor:))
        }
        let pendingLocations = drafts.map { draft -> Location? in
            guard draft.revision == snapshot.revision else { return nil }
            return draft.anchor.flatMap(Location.init(anchor:))
        }
        let requested = Set(publishedLocations.compactMap { $0 } + pendingLocations.compactMap { $0 })
        let placements = Self.placements(for: requested, in: snapshot.files, provider: provider)

        for (thread, location) in zip(threads, publishedLocations) {
            if let placement = location.flatMap({ placements[$0] }) {
                files[placement.row.path, default: File()].rows[placement.line, default: Row(id: placement.row)]
                    .threads.append(thread)
                files[placement.row.path]?.threadCount += 1
                switch thread.actions?.resolution?.isResolved {
                case false?: files[placement.row.path]?.cues.unresolved += 1
                case nil: files[placement.row.path]?.cues.unknown += 1
                case true?: break
                }
            } else if thread.root.hasDiffLocation {
                unavailableThreads.append(thread)
            } else {
                requestThreads.append(thread)
            }
        }
        for (draft, location) in zip(drafts, pendingLocations) {
            if let placement = location.flatMap({ placements[$0] }) {
                files[placement.row.path, default: File()].rows[placement.line, default: Row(id: placement.row)]
                    .drafts.append(draft)
                files[placement.row.path]?.cues.drafts += 1
            } else if draft.anchor != nil || draft.requiresBrowser == true {
                unavailableDrafts.append(draft)
            } else {
                requestDrafts.append(draft)
            }
        }
    }

    private static func threads(in snapshot: HostedReviewSnapshot) -> [Thread] {
        var byID = Dictionary(grouping: snapshot.discussions, by: \.threadID)
        // Walking the original sequence retains both the thread order and each thread's note order.
        return snapshot.discussions.compactMap { note in
            byID.removeValue(forKey: note.threadID).map {
                Thread(root: note, notes: $0, actions: snapshot.threadActions[note.threadID])
            }
        }
    }

    private struct Paths: Hashable {
        let old: Data?
        let new: Data?

        init(old: String?, new: String?, repeatExistingPath: Bool = false) {
            self.old = (old ?? (repeatExistingPath ? new : nil)).map { Data($0.utf8) }
            self.new = (new ?? (repeatExistingPath ? old : nil)).map { Data($0.utf8) }
        }
    }

    private struct Location: Hashable {
        let paths: Paths
        let oldLine: Int?
        let newLine: Int?

        init?(anchor: HostedLineAnchor) {
            guard anchor.oldLine != nil || anchor.newLine != nil else { return nil }
            paths = Paths(old: anchor.oldPath, new: anchor.newPath)
            oldLine = anchor.oldLine
            newLine = anchor.newLine
        }

        init(paths: Paths, line: DiffLine) {
            self.paths = paths
            oldLine = line.oldNumber
            newLine = line.newNumber
        }
    }

    private struct Placement {
        let row: RowID
        let line: DiffLine.ID
    }

    private static func placements(for requested: Set<Location>, in files: [HostedFile],
                                   provider: HostedProvider) -> [Location: Placement] {
        guard !requested.isEmpty else { return [:] }
        let pathsWithFeedback = Set(requested.map(\.paths))
        let filePaths = files.map { Data($0.displayPath.utf8) }
        let fileCounts = Dictionary(filePaths.map { ($0, 1) }, uniquingKeysWith: +)
        var matches: [Location: Placement] = [:]
        var ambiguous: Set<Location> = []
        for (file, path) in zip(files, filePaths) {
            // GitLab positions name the existing path in both fields for an add or delete.
            let repeatsPath = provider == .gitLab && (file.kind == .added || file.kind == .deleted)
            let paths = Paths(old: file.oldPath, new: file.newPath, repeatExistingPath: repeatsPath)
            guard !path.isEmpty, fileCounts[path] == 1, pathsWithFeedback.contains(paths),
                  let diff = file.parsedDiff, !diff.isBinary else { continue }
            for line in diff.hunks.lazy.flatMap(\.lines) where line.kind != .noNewline {
                let location = Location(paths: paths, line: line)
                guard requested.contains(location), !ambiguous.contains(location) else { continue }
                if matches.removeValue(forKey: location) != nil {
                    ambiguous.insert(location)
                } else {
                    let row = RowID(path: path, oldLine: line.oldNumber, newLine: line.newNumber)
                    matches[location] = Placement(row: row, line: line.id)
                }
            }
        }
        return matches
    }
}
