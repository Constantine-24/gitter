import Foundation

/// Turns git's stderr from a failed network operation into a `RemoteOperationError`.
///
/// Pure and total, on `BranchRefusalParser`'s terms: it never runs anything, and it returns
/// `nil` for anything it does not recognise so the caller falls back to
/// `GitError.commandFailed` with git's own words. `ProcessRunner` sets `LC_ALL=C`, so the
/// English wordings below are what git always prints.
///
/// **Priority, not line order.** The checks are made in a fixed order of specificity over the
/// whole text rather than by walking the lines and taking the first hit, for one measured
/// reason: every ssh failure — an unknown host key, a refused key, a host that does not resolve
/// — ends with the same four lines,
///
/// ```
/// fatal: Could not read from remote repository.
///
/// Please make sure you have the correct access rights
/// and the repository exists.
/// ```
///
/// so a rule that read "the repository exists" as "repository not found" would swallow three
/// different causes at once. That block is deliberately keyed on by nothing here: on its own it
/// says only that *something* went wrong, which is git's words and not a diagnosis.
///
/// The same argument applies in the other direction. `git fetch --all` prints the successful
/// remotes' `From …` blocks *above* the failure (measured on git 2.54), so a scan that stopped
/// at the first line it understood would report a success for a failed fetch.
///
/// **Where the wordings come from.** Measured on git 2.54.0 (Apple Git-157) with `LC_ALL=C`,
/// against `.invalid` host names (RFC 2606: they resolve nowhere, so no packet leaves the
/// machine) and one anonymous ssh connection to a public host made with no key and no agent:
///
/// | cause | measured line |
/// |---|---|
/// | ssh, host does not resolve | `ssh: Could not resolve hostname nosuchhost.invalid: nodename nor servname provided, or not known` |
/// | HTTPS, host does not resolve | `fatal: unable to access 'https://nonexistent.invalid/repo.git/': Could not resolve host: nonexistent.invalid` |
/// | host key not in `known_hosts` | `No ED25519 host key is known for github.com and you have requested strict checking.` / `Host key verification failed.` |
/// | ssh key refused | `git@github.com: Permission denied (publickey).` |
/// | no repository there | `fatal: 'nosuch' does not appear to be a git repository` |
///
/// Three rows of the design document's table remain **VERIFY** and are keyed on its wording
/// unchanged, because producing them needs something this task will not do: a credential the
/// server rejects (`Authentication failed for '<url>'`), an authenticated session with a host
/// that hides the repository (`ERROR: Repository not found.`), and a network that is down or
/// filtered (`Connection timed out` / `Operation timed out` / `Network is unreachable` /
/// `Connection refused`). `RemoteFailureParserTests` marks each of those fixtures as unmeasured.
///
/// **No payload carries a credential.** A remote URL may have the credential written into it —
/// `https://<user>:<token>@host/repo.git`, which is what every "clone with a token" guide says
/// to do — and git quotes that URL back verbatim when the operation fails, so every payload
/// produced here goes through `redactingCredentials` first. That function is public for the
/// other half of the problem: anything this parser does *not* recognise is shown in git's own
/// words, and those words carry the same URL.
///
/// **`remote:` lines are the server talking, and diagnose nothing about this connection.** They
/// are dropped before any cause is looked for — see `isServerOutput`. So is ssh's
/// `ssh_askpass: exec(…)` line, which says only that it could not ask — see `isAskpassNoise`.
///
/// **An unknown remote name is not distinguishable here, and is not guessed at.** Measured:
/// `git fetch nosuch` and a configured remote whose path holds no repository print the *same*
/// sentence, differing only in whether the quoted token is a name or a path — which the parser
/// cannot tell apart, since a remote may be configured with any string as its URL. Both are
/// therefore `.repositoryNotFound`, which is true of both. `.noRemote` is reserved for the
/// names `CLIGitBackend` refuses before git runs, where the answer is known without asking.
public enum RemoteFailureParser {
    public static func parse(stderr: String) -> RemoteOperationError? {
        // Lines beginning `remote:` are dropped before anything is diagnosed: see
        // `isServerOutput`. Everything below therefore speaks about *this* connection.
        let lines = Self.lines(of: stderr)
            .filter { !isServerOutput($0) && !isAskpassNoise($0) }

        // Most specific first. Each `first(where:)` walks the whole text, so a success block
        // above the failure cannot end the search early.
        if let line = lines.first(where: { $0.contains("could not read Username for ") }),
            let url = quotedAddress(in: line, after: "could not read Username for ") {
            return .authenticationNeeded(url: url)
        }
        if let line = lines.first(where: { $0.contains("could not read Password for ") }),
            let url = quotedAddress(in: line, after: "could not read Password for ") {
            return .authenticationNeeded(url: url)
        }
        if let line = lines.first(where: { $0.contains("Authentication failed for ") }),
            let url = quotedAddress(in: line, after: "Authentication failed for ") {
            return .authenticationFailed(url: url)
        }
        // Checked before the refused-key case: a strict-checking failure also aborts the
        // authentication, and "we do not trust this host" is the thing to tell the user.
        if lines.contains(where: { $0.contains("Host key verification failed.") }) {
            return .hostKeyNotTrusted
        }
        if let address = lines.compactMap(refusedKeyAddress).first {
            return .authenticationFailed(url: address)
        }
        if let host = lines.compactMap(unreachableHost).first {
            return .unreachable(host)
        }
        if lines.contains(where: { $0.contains("ERROR: Repository not found.") })
            || lines.contains(where: { $0.contains("does not appear to be a git repository") }) {
            return .repositoryNotFound
        }
        return nil
    }

    /// Whether git gave up on one remote out of several: a line that **begins**
    /// `error: could not fetch `, which is what `fetch --all` prints at the end when one of
    /// them failed (measured on git 2.54, exit 1, with the others' refs already updated).
    ///
    /// It is a predicate rather than a cause because that is exactly what it means: several
    /// operations happened and at least one of them did not. `CLIGitBackend.fetch` uses it to
    /// decide whether a single diagnosed cause would be an honest summary.
    ///
    /// `remote:` lines are excluded — a server-side hook may print anything at all, this
    /// sentence included — and the phrase must begin the line, so `hint: error: could not fetch
    /// …` is git quoting itself rather than reporting.
    static func reportsARemoteThatCouldNotBeFetched(stderr: String) -> Bool {
        lines(of: stderr)
            .contains { !isServerOutput($0) && $0.hasPrefix("error: could not fetch ") }
    }

    /// git's refusals of a remote-management command (B2 Task 3) that mean a refusal Gitter
    /// makes itself before git runs — read, should git get there first (a remote added from a
    /// terminal since the check) — or nil for anything else, which stays git's words. `name` is
    /// the remote the command named. Measured on git 2.54 (R19, R21, R22), each with nothing
    /// written:
    ///
    /// | line | exit | refusal |
    /// |---|---|---|
    /// | `error: remote <n> already exists.` (add, rename) | 3 | `.nameProblem(.exists)` |
    /// | `fatal: '<n>' is not a valid remote name` | 128 | `.nameProblem(.invalid)` |
    /// | `fatal: remote name '<n>' is a subset of existing remote '<x>'` (or `superset`) | 128 | `.nameProblem(.nested(x))` |
    /// | `error: No such remote: '<n>'` (rename, remove) / `error: No such remote '<n>'` (set-url) | 2 | `.noSuchRemote(name)` |
    /// | `warning: remote.<n>.url has multiple values` + `fatal: could not set …` (set-url) | 128 | `.severalURLs` |
    public static func remoteAdminRefusal(stderr: String, name: String) -> RemoteAdminRefusal? {
        let lines = Self.lines(of: stderr).filter { !isServerOutput($0) }
        if lines.contains(where: { $0.hasPrefix("error: remote ") && $0.hasSuffix(" already exists.") }) {
            return .nameProblem(.exists)
        }
        if lines.contains(where: { $0.hasPrefix("fatal: ") && $0.hasSuffix("is not a valid remote name") }) {
            return .nameProblem(.invalid)
        }
        for marker in ["is a subset of existing remote ", "is a superset of existing remote "] {
            if let line = lines.first(where: { $0.hasPrefix("fatal: remote name ") && $0.contains(marker) }),
                let other = quoted(in: line, after: marker) {
                return .nameProblem(.nested(redactingCredentials(other)))
            }
        }
        if lines.contains(where: { $0.hasPrefix("error: No such remote") }) { return .noSuchRemote(name) }
        if lines.contains(where: { $0.hasPrefix("warning: ") && $0.hasSuffix("has multiple values") }),
            lines.contains(where: { $0.hasPrefix("fatal: could not set ") }) {
            return .severalURLs
        }
        return nil
    }

    /// Git's stderr as it is shown when it is not diagnosed — a partial `fetch --all`, or words
    /// the parser does not recognise: redacted (`redactingCredentials`), and without ssh's
    /// askpass line (`isAskpassNoise`), every other line kept as git wrote it.
    public static func gitsOwnWords(_ stderr: String) -> String {
        let kept = lines(of: stderr).filter { !isAskpassNoise($0) }
        return redactingCredentials(kept.joined(separator: "\n"))
    }

    /// `text`'s lines, ending at `\n` **or `\r\n`**, which Swift reads as one `Character` — so
    /// a split on `"\n"` alone does not break there. ssh ends every line `\r\n` (measured
    /// through `git fetch`, stderr a pipe), and those lines came out glued to git's next one: a
    /// refused key was then no longer a line of its own, and nothing found it. A lone `\r` —
    /// git's progress redrawing itself — stays inside its line, as before.
    static func lines(of text: String) -> [String] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
            .map(String.init)
    }

    /// Whether `line` is ssh saying that it could not run its askpass program — `ssh_askpass:
    /// exec(/usr/X11R6/bin/ssh-askpass): No such file or directory`, measured in Task 11's
    /// review with real, isolated OpenSSH.
    ///
    /// The streaming runner sets `SSH_ASKPASS_REQUIRE=force` when the environment names no
    /// askpass, so that ssh never stops on a terminal (see `ProcessRunner.runStreaming`); on a
    /// Mac with no askpass installed every passphrase or host-key question then prints this
    /// line, **above** the real cause (`Permission denied (publickey).`, `Host key verification
    /// failed.`). It says only that ssh could not ask, so it is dropped before anything is
    /// diagnosed or shown. A `remote:` line is the server's, and is not this.
    static func isAskpassNoise(_ line: some StringProtocol) -> Bool {
        line.hasPrefix("ssh_askpass: ")
    }

    /// Removes remote address userinfo from bounded prose.
    public static func redactingCredentials(_ text: String) -> String {
        DiagnosticRedaction.prose(text)
    }

    /// Whether `line` is the *server* talking rather than this connection.
    ///
    /// Everything git prints with a `remote:` prefix came back over the wire from the other
    /// end — a hook's output, a hosting service's advice — and from Task 5 on, when push joins
    /// this parser, such lines are routine rather than exceptional. A `pre-receive` hook that
    /// prints `Permission denied (publickey)` is describing *its* world, and reading it as a
    /// cause here produced `.authenticationFailed(url: "remote")`: a payload that is not even
    /// an address. They are dropped before any cause is looked for; `PushPorcelainParser` is
    /// where they are read, as the messages they are.
    ///
    /// **Internal rather than private because `PushPorcelainParser` asks the same question.**
    /// It used to ask its own way — `remote:` at column 0, where this one trims first — so a
    /// line git had indented was the server talking to one of them and this connection to the
    /// other. One predicate, one answer: the leading whitespace is not part of the question.
    static func isServerOutput(_ line: some StringProtocol) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(serverPrefix)
    }

    /// The `remote:` prefix itself, shared with `PushPorcelainParser`, which strips it.
    static let serverPrefix = "remote:"

    private static func refusedKeyAddress(in line: String) -> String? {
        DiagnosticRedaction.sshDenialAddress(in: line)?.address
    }

    /// The host `line` says could not be reached, or git's whole line when it named no host —
    /// half a sentence would be worse than all of git's. `nil` when the line is not about
    /// reachability at all.
    private static func unreachableHost(in line: String) -> String? {
        // HTTPS (curl, via git): `… Could not resolve host: nonexistent.invalid`. Measured.
        if let range = line.range(of: "Could not resolve host: ") {
            return hostName(startingAt: line[range.upperBound...]) ?? redactedLine(line)
        }
        // ssh: `ssh: Could not resolve hostname nosuchhost.invalid: nodename nor servname …`.
        // Measured. The host ends at the colon that introduces the resolver's own reason.
        if let range = line.range(of: "Could not resolve hostname ") {
            return hostName(startingAt: line[range.upperBound...]) ?? redactedLine(line)
        }
        // VERIFY, unmeasured: a network that is down, filtered or silent. ssh's shape is
        // `ssh: connect to host <host> port 22: <reason>`; git's HTTPS shape names the host
        // inside a longer curl sentence, so that one falls back to the whole line.
        guard line.contains("Connection timed out") || line.contains("Operation timed out")
            || line.contains("Network is unreachable") || line.contains("Connection refused")
        else { return nil }
        guard let range = line.range(of: "connect to host ") else { return redactedLine(line) }
        return hostName(startingAt: line[range.upperBound...]) ?? redactedLine(line)
    }

    /// The host name at the start of `rest`: everything up to the first whitespace, quote or
    /// colon, and `nil` when that is nothing.
    ///
    /// The bound matters because these rules read *forwards* from a phrase, and the text they
    /// read forwards into includes a URL git is quoting. A repository whose path contains
    /// `Could not resolve host: ` — a file name may — put the rest of git's sentence into the
    /// payload, since the search found the phrase inside the URL and then took everything
    /// after it. A host name stops where a host name stops.
    private static func hostName(startingAt rest: Substring) -> String? {
        let end =
            rest.firstIndex(where: { $0.isWhitespace || $0 == "'" || $0 == "\"" || $0 == ":" })
            ?? rest.endIndex
        let host = redactingCredentials(String(rest[..<end])).trimmed
        return host.isEmpty ? nil : host
    }

    private static func redactedLine(_ line: String) -> String {
        redactingCredentials(line).trimmed
    }

    private static func quotedAddress(in line: String, after prefix: String) -> String? {
        guard let raw = quoted(in: line, after: prefix) else { return nil }
        return DiagnosticRedaction.address(raw) ?? DiagnosticRedaction.redactedAddress
    }

    /// The last quote on the line can close an address that itself contains a quote.
    private static func quoted(in line: String, after prefix: String) -> String? {
        guard let start = line.range(of: prefix),
            let open = line[start.upperBound...].firstIndex(of: "'"),
            let close = line.range(of: "'", options: .backwards),
            open < close.lowerBound
        else { return nil }
        return String(line[line.index(after: open)..<close.lowerBound])
    }
}

extension String {
    fileprivate var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
