import Foundation

/// Parses the output of `git for-each-ref` with the seventeen-field format
/// `%(refname) %(objectname) %(HEAD) %(upstream:short) %(objecttype) %(*objectname)`
/// `%(upstream:track) %(upstream:remotename) %(upstream:remoteref)`
/// `%(symref) %(push:remotename) %(push:remoteref)`
/// `%(taggername) %(taggerdate:iso-strict) %(contents:subject) %(upstream) %(worktreepath)`, NUL-separated,
/// into a `RefCollection`.
///
/// The sixth `%(*objectname)` field is the *peeled* object: for an annotated tag it is the
/// commit the tag object points at — through a tag of a tag, all the way (B18) — and it is
/// empty for everything else. Fields 7–9 say where the branch fetches from, 11–12 where it
/// pushes to — two different things (see `Branch.pushRemote`) — and field 10 is `%(symref)`,
/// which is non-empty exactly for a symbolic ref. Fields 13–15 are read for an annotated tag
/// only: a lightweight tag has no tagger, and its `%(contents:subject)` is the commit's
/// subject, not the tag's (B18).
///
/// Field 16 holds the full configured tracking ref, including a custom fetch destination.
/// The last field, `%(worktreepath)` (B3 Task 2, R14), is the worktree a local branch is checked out
/// in — this one included, which is why `checkedOutAt` is left nil for the row `%(HEAD)` marks.
/// It is the one field that can hold a newline (a worktree's path can; a ref name, an id and the
/// one-line subject cannot), and git ends each record with a newline, so a record is read as its
/// line plus every following line that has no NUL in it: a new record always has at least five
/// NUL-separated fields, and a path never holds a NUL. The newline git ends the output with is
/// not part of any path.
///
/// Every field after the fifth is optional: a line with only the first five, six, nine, eleven,
/// twelve or fifteen is still accepted. In the sixteen-field format the last field was
/// already the worktree path. Older fixtures keep parsing with the missing fields unset.
///
/// `RefParser` knows nothing about which remotes are *configured* — that is `git remote -v`
/// and `RemoteParser` — so the `RefCollection` it returns has none.
public enum RefParser {
    private static let localBranchPrefix = "refs/heads/"
    private static let remoteBranchPrefix = "refs/remotes/"
    private static let tagPrefix = "refs/tags/"

    public static func parse(_ data: Data) -> RefCollection {
        let text = String(decoding: data, as: UTF8.self)

        var localBranches: [Branch] = []
        var remoteBranches: [Branch] = []
        var tags: [Tag] = []
        var walkedRefs: [String: String] = [:]

        for line in records(text) {
            let fields = line.split(separator: "\u{0}", omittingEmptySubsequences: false)
            guard fields.count >= 5 else { continue }

            let refname = String(fields[0])
            let sha = String(fields[1])
            if refname != "refs/stash" { walkedRefs[refname] = sha }
            let headMarker = fields[2]
            let upstreamField = String(fields[3])
            let objectType = fields[4]
            let peeled = fields.count >= 6 ? String(fields[5]) : ""
            let trackField = fields.count >= 7 ? fields[6] : nil
            let remoteNameField = fields.count >= 8 ? String(fields[7]) : ""
            let remoteRefField = fields.count >= 9 ? String(fields[8]) : ""
            let symrefField = fields.count >= 10 ? String(fields[9]) : nil
            let pushRemoteField = fields.count >= 11 ? String(fields[10]) : ""
            let pushRefField = fields.count >= 12 ? String(fields[11]) : ""
            let taggerField = fields.count >= 13 ? String(fields[12]) : ""
            let taggerDateField = fields.count >= 14 ? String(fields[13]) : ""
            let subjectField = fields.count >= 15 ? String(fields[14]) : nil
            let fullUpstream = fields.count >= 17 ? String(fields[15]) : ""
            let worktreeField = fields.count >= 16 ? String(fields[fields.count - 1]) : ""

            if refname.hasPrefix(localBranchPrefix) {
                let name = String(refname.dropFirst(localBranchPrefix.count))
                guard !name.isEmpty else { continue }
                let upstream = upstreamField.isEmpty ? nil : upstreamField
                // git reports "." as the remote name when the upstream is another *local*
                // branch. "." is not a remote — `git remote add .` is refused outright — so it
                // is not passed off as one; such a branch has an `upstreamRef` but no
                // `upstreamRemote`, which is what `tracksLocalBranch` reads.
                let upstreamRemote =
                    (remoteNameField.isEmpty || remoteNameField == ".") ? nil : remoteNameField
                let pushRemote =
                    (pushRemoteField.isEmpty || pushRemoteField == ".") ? nil : pushRemoteField
                localBranches.append(
                    Branch(name: name, sha: sha, isHead: headMarker == "*", upstream: upstream,
                           tracking: Tracking.parse(trackField, hasUpstream: upstream != nil),
                           upstreamRemote: upstreamRemote,
                           upstreamRef: remoteRefField.isEmpty ? nil : remoteRefField,
                           pushRemote: pushRemote,
                           pushRef: pushRefField.isEmpty ? nil : pushRefField,
                           checkedOutAt: worktreeField.isEmpty || headMarker == "*" ? nil : worktreeField,
                           fullUpstreamRef: fullUpstream.isEmpty ? nil : fullUpstream)
                )
            } else if refname.hasPrefix(remoteBranchPrefix) {
                let name = String(refname.dropFirst(remoteBranchPrefix.count))
                // A remote-tracking branch is always "<remote>/<branch>".
                guard let slashIndex = name.firstIndex(of: "/") else { continue }
                if let symrefField {
                    // `<remote>/HEAD` is a *symbolic* ref, and git says so outright — which is
                    // the only reliable test: guessing from the name ("is everything after the
                    // first slash exactly HEAD?") lets `up/stream/HEAD` through for a remote
                    // whose own name contains a slash, and hides a non-symbolic ref that
                    // merely happens to be called HEAD, along with the commits it holds.
                    guard symrefField.isEmpty else { continue }
                } else {
                    // Output recorded before `%(symref)` was in the format: fall back to the
                    // name, which is right for every single-component remote name.
                    guard name[name.index(after: slashIndex)...] != "HEAD" else { continue }
                }
                remoteBranches.append(
                    Branch(name: name, sha: sha, isHead: headMarker == "*", upstream: nil)
                )
            } else if refname.hasPrefix(tagPrefix) {
                let name = String(refname.dropFirst(tagPrefix.count))
                guard !name.isEmpty else { continue }
                // An annotated tag's own `objectname` is the tag object, which is no use for
                // pointing at a row in the graph; prefer the commit it peels to. The tag object
                // is kept as `objectID`: it is what the ref holds, and what a compare-and-delete
                // names (B19).
                let isAnnotated = objectType == "tag"
                tags.append(
                    Tag(name: name, sha: peeled.isEmpty ? sha : peeled, isAnnotated: isAnnotated,
                        objectID: sha,
                        tagger: isAnnotated && !taggerField.isEmpty ? taggerField : nil,
                        date: isAnnotated ? Self.date(taggerDateField) : nil,
                        subject: isAnnotated ? subjectField : nil,
                        isSymbolic: !(symrefField ?? "").isEmpty)
                )
            }
            // Other refs (refs/stash, refs/notes/...) are not listed; `walkedRefs` has them.
        }

        localBranches.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        remoteBranches.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        tags.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // String-keyed history refs coalesce Unicode spellings that Git distinguishes.
        // Look up only the checked-out branch's upstream by bytes in this same listing.
        var tracking: CheckedOutTracking?
        if let head = localBranches.first(where: \.isHead), let upstream = head.fullUpstreamRef {
            // Match the original bytes for both names. Decoding first would turn an invalid
            // byte and a literal U+FFFD into the same ref. Worktree-path continuation lines
            // have no NUL and cannot match either complete ref prefix.
            let rawRows = data.split(separator: 0x0a)
            let headPrefix = ("refs/heads/" + head.name + "\u{0}").utf8
            let headFields = rawRows.first { $0.starts(with: headPrefix) }?.split(separator: 0, omittingEmptySubsequences: false)
            if let headFields, headFields.count >= 17, headFields[2].elementsEqual("*".utf8),
                headFields[15].elementsEqual(upstream.utf8) {
                let prefix = (upstream + "\u{0}").utf8
                let fields = rawRows.first { $0.starts(with: prefix) }?.split(separator: 0, maxSplits: 5, omittingEmptySubsequences: false) ?? []
                let object = fields.count >= 5 ? String(decoding: fields[1], as: UTF8.self) : nil
                let commit = fields.count >= 5 && fields[4].elementsEqual("commit".utf8) ? object : nil
                tracking = CheckedOutTracking(upstreamObject: object, upstreamCommit: commit)
            }
        }
        return RefCollection(
            localBranches: localBranches, remoteBranches: remoteBranches, tags: tags, walkedRefs: walkedRefs,
            checkedOutTracking: tracking)
    }

    /// The output cut into records: each line, with the lines that follow it and hold no NUL —
    /// the rest of a `%(worktreepath)` with a newline in it — joined back on with their newlines.
    /// Without the final newline git ends the output with, and without lines that belong to no
    /// record.
    private static func records(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        var records: [String] = []
        for line in lines {
            if !line.contains("\u{0}"), let last = records.last,
                last.split(separator: "\u{0}", omittingEmptySubsequences: false).count >= 16
            {
                records[records.count - 1] = last + "\n" + line
            } else {
                records.append(String(line))
            }
        }
        return records
    }

    /// `%(taggerdate:iso-strict)` — `2023-11-16T02:00:00Z` or `…+04:00` — or nil when empty
    /// (a tag object written without a tagger line) or unreadable.
    ///
    /// One shared, `Sendable` style rather than an `ISO8601DateFormatter` per tag (fix round 1:
    /// measured ~0.8 µs a parse against ~120 µs for a new formatter). It reads git's
    /// `iso-strict` shapes exactly as that formatter did (`RefParserTests.taggerDatesParse`); it
    /// would also take fractional seconds, which git never prints there.
    private static func date(_ field: String) -> Date? {
        guard !field.isEmpty else { return nil }
        return try? taggerDateStyle.parse(field)
    }

    private static let taggerDateStyle = Date.ISO8601FormatStyle()
}
