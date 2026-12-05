# Developing Gitter

How Gitter is built, packaged and tested, how the code is laid out, and the debug harness. What the app does is in the [user guide](GUIDE.md).

## Design decisions

| Area | Decision | Rationale |
|---|---|---|
| UI | SwiftUI, AppKit where SwiftUI falls short | Most Mac-native result |
| Git access | `/usr/bin/git` via `Process`, behind a `GitBackend` protocol | SSH agent, credential helpers, signing and hooks work for free. libgit2 can be added behind the same protocol for hot read paths |
| Deployment | macOS 26.0 minimum, macOS 27 SDK | Dev machine runs 27 |
| Project | xcodegen `project.yml` -> `Gitter.xcodeproj`; `GitCore` local SwiftPM package | Xcode workflow for the app; `swift test` for the core, capped by `scripts/test-gitcore.sh` |
| Staging | Patches built in-process (`PatchBuilder`) and applied with `git apply --cached`, never a hand-rolled index writer | The same command a user would run themselves; hunk- and line-level staging fall out of the same code path as whole-file staging |
| Dirty switch | git's default — carry non-conflicting changes, refuse otherwise. No force; the refusal offers Stash and Continue, never an automatic stash | A refusal that changes nothing is a better answer than a stash the user did not ask for |
| Stash retention | Apply by full object ID after checking fresh list membership. Keep entries, including empty entries and discard records. Disable Drop Stash and explain why in its menu | Git drops by reflog position. Another Git process can change that position between the check and the delete |
| Discard | Record tracked changes first in a temporary index, then use `git restore` or a reverse `git apply`. Move untracked items to the Trash | The copy lives in the ordinary Stashes list and survives a recorded refusal, a failed write and a successful Undo Discard |
| Clipboard diffs | Copy a file, hunk, or all changes in the selected diff view. Check the pasted patch and clean target files, preview, recheck the destination, and apply to the worktree | Users can transfer changes between worktrees and stage them after reviewing the result |
| Delete | `git branch -d` first, then `-D` only from the warning its refusal opened, and only if the tip is still the one that warning named | `-d` is git's own authority on "is this merged", and it changes nothing when it refuses |
| Remotes | git's own transports and credentials; `fetch`, then merge or rebase, instead of `git pull`; an explicit-sha lease on every force; no prune on fetch; one tag at a time, never replaced, the remote delete leased | Nothing to store or ask for; every step of a pull is one Gitter can explain and stop; the lease the automatic fetch cannot arm |
| Conflicts | Blocks rebuilt from the index stages with `git merge-file`, the Result composed and edited in memory (focus mode) and written once; git's own `--continue` / `--skip` with the message file written back, behind readiness checks of Gitter's own | The worktree file can hold anything (rerere, hand edits, marker-like code); git keeps the author, the date and the sequence, and Gitter refuses before git runs where git would lose something silently |
| Remotes housekeeping | A dry-run listing on the lane, then a per-ref compare-and-delete on the ids the sheet showed; stranded commits counted once as a union and kept as branches before anything is deleted; URLs read as configured; a failed `remote rename` / `remove` read back, never assumed a no-op | `fetch --prune` deletes whatever the server lacks at that moment; remote-tracking refs have no reflog; `remote -v` shows the rewritten URL; git leaves half-done state under a held lock |
| History actions | A plan read first (order, left out, may be skipped, replayed, already pushed), shown on a sheet, made again by the run and refused on any difference; full commit ids and `refs/…` names in every vector; tags deleted by compare-and-delete with the receipt kept in the app | A sheet is a promise only if the run checks it; a short name can mean a tag; tags have no reflog |
| Navigation | Compare reads both tips to ids once and every count, list and diff from those ids (`log --left-only` / `--right-only` over the symmetric range, the changes by `diff-tree` from the merge base); worktree removal behind Gitter's own check, made again in full before git runs, with git's settings forced; worktrees added only on a branch named in full and read back | A branch can move mid-read; a two-dot `log` disagrees with the count under clock skew; `worktree remove` deletes ignored files, hidden edits and nested repositories without asking, and `worktree add` creates or detaches what it guesses |
| Windows | `WindowGroup(for: RepositoryWindow.self)`, one `RepositoryStore` per window made by `@State private var store = AppModel.windows.makeStore()`; a `WindowRegistry` routes every open; Gitter's own reopen list, restoration off; a window still writing or mid-change hides instead of closing (`WindowCloseProxy` as its delegate) and comes back on the next open of its repository | A store per window keeps sheets, lanes and fetch schedules apart; routing keeps one index to one store; restoration cannot be told what Gitter's list knows, and a killed launch could leave state that restores no window; a hidden window's live store is the one an open finds, so its work is never run twice nor its ending lost |
| Quit | One `QuitFlow` for menu, quit Apple Event, delegate and harness. `LocalQuitRequest` tracks running local writes across stores and shows their results in a modeless `LocalQuitPanel`. Quit tracks writes already running on a remote. A result needing attention during sheet dismissal or termination delivery calls off Quit before `QuitGuard` checks drafts and live remote activity. Each held quit Apple Event is answered once | Local writes, their refreshes and their completion handlers need the regular run loop. AppKit's termination loop can hold up that work, and an attached sheet can prevent AppKit from asking the delegate at all. The event reply tells the sender whether Quit went ahead |
| Packaging and the log | A script that builds from a clean tree only, with the commit count as the build number and the commit in `Info.plist`, re-signs with the identity you name, checks the result before the DMG and can notarize it; the log fed by a `CommandLog` sink at `CLIGitBackend`'s three git seams, written by one serial queue, never installed under the test host | Every DMG maps to a commit and says which in About; an ad-hoc identity is the binary's hash, so every build would lose macOS's folder grants; one place sees every git call, and a queue keeps the order lines were given in from any thread |
| Syntax colours | Tree-sitter through its Swift binding, in a local `Syntax` package with one package per grammar, every version exact; queries run off the main actor, per file, after the diff or the columns are already on screen; only the colour of code characters changes, and a line whose text is not the line the colours were read from stays plain | A parser reads the file, so no regular expressions to get wrong on nested strings and comments; exact pins give the same code from every resolve without a committed `Package.resolved`; a diff that shows later than before, or a colour at the wrong offset, is worse than none |
| Scope | Browsing, diffs, staging, commit, branch and remote operations, stash and discard, conflict resolution and continuing an operation, cherry-pick, revert, rebase onto a commit, tags, remotes housekeeping, the sidebar filter, comparing branches and worktrees, syntax colours for 18 languages, and the sidebar's recent branches, branch folders and folding are done | Each milestone keeps the promise before it adds the next way to lose work |

### Confirmed Pull

A diverged Pull captures a `PullReview` after Fetch for a remote upstream, or from the local
snapshot for a local upstream. It records the worktree root, the full local branch and configured
upstream refs, both ref-tip object IDs, and the device and inode of the worktree and its own
Git administrative directory. The upstream ref can hold an annotated tag object.
The review keeps that raw object ID so it can detect replacement and records the peeled commit
ID for the ahead and behind counts and integration. The sheet keeps the captured branch name,
upstream name and counts. A refresh that finds a mismatch or cannot verify the review latches
the explanation and disables the confirmation until the sheet closes.

The answer carries the exact review the sheet displayed into the admitted write. GitCore checks
the resolved worktree root against Git's own `rev-parse --show-toplevel`, then checks the
checked-out branch, configured upstream ref and both tip IDs in one `for-each-ref` read. Ref
names are matched by their full UTF-8 bytes. For non-ASCII names, GitCore filters the listing
by bytes because macOS process arguments can decompose them. GitCore also verifies the effective
upstream commit by peeling the captured object ID. It recounts the reviewed commits and checks
the active Git replacement mapping, which can affect their content even with identical counts. A mismatch or failed read stops the write and
reports the reason. A **Stash and Continue** for a confirmed Pull rechecks that review before
`stash push` and again before retrying the selected integration without fetching. If the second
check refuses, the saved stash and its **Apply and Keep Stash** recovery action stay available.

Git receives the full peeled upstream commit ID for both merge and rebase. Gitter's messages
still name the upstream. Git's default merge subject can name the ID, and a configured
`pre-rebase` hook still runs with that exact ID as its first argument. Git has no way to make
these commands conditional on the expected checked-out branch and both tips in one atomic
operation. The fixed operand preserves the reviewed upstream target if its ref moves between
the final check and the start of Git. An external process can still change the checkout, local
branch or history during that interval.

## Build & run

```sh
brew install xcodegen
xcodegen generate && xcodebuild -resolvePackageDependencies -project Gitter.xcodeproj -scheme Gitter -clonedSourcePackagesDirPath .build/SourcePackages
open Gitter.xcodeproj
```

The second line is the one-time resolve of the Tree-sitter packages (see "Syntax colours" below). It
needs the network, and the first run takes a while because the Kotlin grammar's repository history is
large (about 470 MB as a mirror). Run it again only when a pin in `Syntax/Package.swift` changes.
Xcode's own window doesn't use `.build/SourcePackages`: opening the project there resolves the
packages again into its DerivedData folder, which can use the network and take a while the first
time. The command-line builds below never do.

Or build headlessly, which never resolves anything:

```sh
xcodegen generate && xcodebuild -project Gitter.xcodeproj -scheme Gitter -configuration Debug -derivedDataPath .build/DerivedData -clonedSourcePackagesDirPath .build/SourcePackages -disableAutomaticPackageResolution build
```

## Packaging and installing

Gitter is shipped as a DMG for Apple Silicon, made by one script from a clean tree. A release is signed
with a Developer ID and notarized:

```sh
bash scripts/package.sh --sign "Developer ID Application: <name> (<team>)" --notarize "<profile>"
```

For your own Macs, a self-signed build is enough:

```sh
bash scripts/package.sh --sign "Gitter Local Signing"
```

It builds an arm64 Release whose build number is the commit count and whose `Info.plist` holds the
commit, re-signs it with the identity you name (without `--sign` it stays ad-hoc),
checks the signature, the hardened runtime, the architecture, the stamped version and the absence of
the Debug harness, and writes `dist/Gitter-<version>-<build>.dmg`; `GITTER_DIST_DIR` also gets a copy,
moved into place whole, for a synced folder. `--notarize <profile>` needs a Developer ID Application
identity: it signs with a secure timestamp, submits the app to Apple's notary service with the
`notarytool` keychain profile you stored, staples it, builds and signs the DMG, notarizes and staples
that too, and checks both with `spctl` before the DMG takes its final name. Every build also refuses
an app that carries `get-task-allow`. `bash scripts/package-selftest.sh` pins the refusals on a scratch clone, and that a
clean tree and a `--sign` with a value get past them to the build.
**A release** is a full GitHub release, not a pre-release or a draft, tagged `vX.Y.Z` to match
`MARKETING_VERSION` in `project.yml`, with the notarized DMG attached as an asset. The update check
asks GitHub for the latest release: a pre-release or a draft is never found, a latest release whose tag is not
a version is never offered (a manual check says it could not read the answer), and a release with no `.dmg` asset sends **Download** to the release page instead
of the DMG. Gitter 0.2.0 has no checker, so its users update by hand once.
[`docs/INSTALL.md`](INSTALL.md) is the whole path: download, the Command Line Tools, updating, keeping one copy
in `/Applications`, the log, and building your own DMG.

The app icon is drawn by `scripts/make-icon.swift`, once per pixel size, and the PNGs and `Contents.json` it writes are committed; after changing the drawing, re-run `swift scripts/make-icon.swift Gitter/Assets.xcassets/AppIcon.appiconset`.

**Which build is this.** Gitter › About Gitter shows the version, the build number and, for a
packaged build, the commit: "Version 0.2.0 (440, 99be6f3)". A build from Xcode shows "Version 0.2.0
(1)".

**The log.** Git command entries, banners, notices and alerts go to
`~/Library/Logs/Gitter/gitter.log` alongside the launch header and each window's open and close
events. `CommandLogEntry` redacts arguments by Git operand role and scans failure text and
outcome messages before truncating them. `DiagnosticRedaction` handles complete addresses,
argument roles and prose separately. It can replace an ambiguous address with
`[redacted address]` while keeping surrounding diagnostics. Remote display and copy can keep a
usable SSH login. Banners, notices and hidden-window alerts redact diagnostic text at their
presentation and logging boundaries. See [`docs/INSTALL.md`](INSTALL.md) §5 for what can appear
in the log. The file rotates at 2 MB, keeps five files on the Mac, and waits at most two seconds
for a flush during quit. **Help › Show Logs** opens the folder in Finder. The tests never install
the file (`TestHost`), and a Debug harness launch writes only to the folder its `GITTER_LOG_DIR`
names — none at all without one, where Show Logs says "This launch keeps no log."

## Tests

```sh
bash scripts/test-gitcore.sh
```

That is the GitCore gate: `swift test` in `GitCore/` at a parallel width of 8. It prints the width
and the run's total time, passes any arguments on to `swift test` and exits with its status
(`GITTER_TEST_WIDTH` sets another width). It is capped because Swift Testing runs every test at
once by default, and that saturates the cooperative thread pool inside the test process: each
`await` then waits for a thread, and a test that times its own work fails on the queue, not on
the work. The load comes from the run itself — 28 external `yes` loops left the flaky tests at
their idle times. At width 8 every run was green and faster: five runs at the end of milestone
E1 took 215–218 s, against 264–297 s for the two uncapped ones. The width is Swift Testing's
experimental `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`, so nothing depends on it: a plain
`cd GitCore && swift test` passes too, because no test asserts a wall-clock upper bound that load
can exceed. A hang is caught by a ten-minute `.timeLimit`, a latency is measured on the runner's
own clock, and "it did not happen" is a counted event.

Or all three test targets — `GitCoreTests`, the app's `GitterTests` and the syntax package's
`GitterSyntaxTests` — through the scheme. Run it with no network, as every build and test command
of this milestone does:

```sh
xcodegen generate && GIT_ALLOW_PROTOCOL=file GIT_SSH_COMMAND=/usr/bin/false GIT_TERMINAL_PROMPT=0 \
  xcodebuild -project Gitter.xcodeproj -scheme Gitter -configuration Debug \
  -clonedSourcePackagesDirPath .build/SourcePackages -disableAutomaticPackageResolution -scmProvider system test
```

`GitterTests` (1 347 tests in 98 suites) is hosted by the app and pins the wording the UI shows
and the decisions made from it: `OperationWording`, `RemoteWording`, `StashWording`,
`DiscardWording`, `ConflictWording`, `ContinueWording`, `HistoryWording`, `TagWording`,
`RemoteAdminWording` (the housekeeping sheets, notices, half-done states and the menus' reasons),
`CompareWording` and the compare menus' reasons, `WorktreeWording` (the rows, marks, menus' reasons,
the Add and Remove sheets and every partial outcome), the sidebar filter (`SidebarFilter`), the
sidebar's layout (`SidebarLayout`: Recent, the branch folders, the stash limit, what a section
shows and counts), its words (`SidebarWording`), the folding kept per repository and the branch
activity read beside each snapshot (`SidebarStoreTests`), a linked
worktree's watched paths and discard fingerprint,
when the worktree state's read starts and is written (`WorktreeReadSchedule`), a held branch's
switch refused before anything runs, the no-URL gates, Copy URL's redaction, the banners' height, the commit list's set selection, the deleted tags' receipts in the store, the pull-request link extraction and
the notices' lifetime, which files a discard is offered for and when its sheet reads git again,
which refusals Stash and Continue answers, when the toolbar reveals a lane's activity, the
what the resolver offers for each kind (`ResolverOffer`), focus mode's shell (`ResolverShell`: the card, the toolbar, the
sidebar's rows, the bars, the centre, Escape) and its palette, the resolver's Result
(`ResolverDocument`: chunks, takes, spanning edits, typed line endings, the bytes written with
GitCore's final-newline rule, leftover markers; `ResolverHistory`'s undo steps), and every state of the
operation bar and the composer's prefill, and the launch guard's decisions (`DebugLaunchGuard`),
and the diagnostics log: its lines (`LogLine`), the file's order, rotation, recreation and stop
(`LogFileWriter`, in a temporary folder only), the events a store and the window registry write, the
quit question's answer, Show Logs' failures and a launch with no writer through a seam, the quit's
bounded flush with a writer stuck on a hung write, and the About panel's version and its credits
line, with a check that `Acknowledgements.txt` is in the app's Resources.
Under a test host the app reopens no repository, starts no automatic fetch and adds nothing to
Open Recent, and keeps no list of open repositories (`TestHost`). Every test's store keeps its settings in a scratch defaults suite of
its own, named by a path inside its own temporary folder and removed with it (`makeTestStore`, or
`makeTestStore(on:)` for a test that reads that suite's domain by name),
so a run never touches the repository you last had open or the app's real `dev.penzin.Gitter`
defaults, and leaves nothing in `~/Library/Preferences`; `DefaultsIsolationTests` reads the real
domain before and after each of its tests, never writing it, and tests the reopen and Open
Recent decisions.

**One support library for both test targets.** `GitCoreTestSupport`, a library in GitCore's
package with no dependency on GitCore itself (one that had it would link a second, static copy of
GitCore into the app's test bundle), holds what both test targets need: `CallUnderTest`, the wait
every guarded call goes through, and `StuckCall`; `neverCameBack` and `Issue.isNeverCameBack`;
`TestGitEnvironment.isolated`; and `waitForExit`, which waits for a process's exit on kqueue's
`NOTE_EXIT` instead of polling. `GitCoreTests` and `GitterTests` (through `project.yml`) import it,
and the app never links it — the Release build has no trace of it.

**GitterTests runs on isolated real git.** Every git a GitterTest causes runs under
`TestGitEnvironment.isolated`, from that library (your git configuration and system configuration
are not read, no ssh agent or askpass, only the `file` transport): `makeTestStore`, `ScratchRepo`,
`TestBackend` and the scratch registries refuse to run without it, and a control reads `git config
--show-origin --list` through a store's own backend and asserts that nothing comes from outside the
repository. `ScratchRepo` makes a temporary repository (with an optional local bare remote) and
removes only its own directory. `waitUntilIdle` waits for a store's lane, mutation, worktree read,
scheduled refresh and last commit search to settle, bounded by a ten-minute `.timeLimit` through `CallUnderTest`.
Store-level flows run on that real git. They cover stash applies that conflict or apply partly,
Stash and Continue after a refused `track`, `detach` and create-and-switch, and a Continue
refusal, its sheet and the retry
(including the index changing between the sheet and Continue, and everything unstaged). Two
windows' stores, `WindowRegistry` routing and the reopen list, `QuitFlow` and `QuitGuard` over
several stores, the quit Apple Event's replies (over a recording fake of the reply seam) and a
window closed while its push is still running (a push held by a `receivepack` script until the
test lets it go) are tested the same way. `LocalMutationOutcomeTests` holds a commit and its
refresh separately, checks attention after a failed refresh, and checks that a partial discard
keeps Undo Discard. `LocalQuitFlowTests` covers cancellation and timeout, hidden-window results,
remote failures and pull integration during the wait, confirmed housekeeping, write admission,
drafts, and held Apple Event replies. `LocalQuitPresentationTests` checks the panel's controls,
including Keep Open as the default after success and Show Repository for affected repositories.

**A test backend over real git.** `TestBackend` (GitterTests) forwards all 116 calls from the twelve
backend protocols to a real `CLIGitBackend` on the test's scratch repository, and lets a
test act at any one call: run code before or after it (`hook`), make the next one throw without
running git (`fail`), park the next one until the test lets it go (`hold`, on a `StuckCall`),
replace a history row lookup (`replaceHistoryRow`), and read the calls in order (`calls`).
`releaseAll()` ends every hold at teardown.
A call is named by a typed `TestBackend.Call` whose raw value is the method's own `#function`
spelling, so a misspelt name does not compile; the forwarder hands in its own key, which is checked
at run time and, for every forwarder, by a test that reads the source. `StashRetentionTests`
changes the stash list across apply, checks the observed list state and covers Undo messaging
after external removal. `StashNoticeApplyTests` checks recovery actions matched by SHA, including
the Trash-only remainder of a Discard All notice. Other cases include a reload that fails after
a commit (`InjectedFailureTests`), a window closed during a held commit or push (`HiddenWindowTests`) and
every request made while a change is held (`RequestsDuringChangeTests`).

`GitCoreTests` mostly runs real `git` against temporary repositories. The remote tests use local
bare repositories to stand in for a server, with a second clone as "the colleague" who pushes
in between. A test also scans `GitCore`'s sources for forbidden force flags. The suite isolates
itself from your git configuration (`GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_NOSYSTEM=1`) and never
touches the network: the transports other than `file` (and a fake ssh one test needs) are refused,
and an inherited `GIT_SSH_COMMAND` or `GIT_CONFIG_*` is cleared first.

The standalone GitCore baseline recorded at the 0.8.7 stash visibility milestone was 1,908
test cases with **111 expected failures**. The deliberate negative controls make an assertion
fail inside `withKnownIssue` to prove it can fail. The count fell from 117 when six
`CommandLogTests` pins for credential leaks became ordinary regression assertions.

- Four come from the two controls in `WorktreeAssertions.swift`, which change a file and then
  pass an empty baseline to `assertWorktreeUnchanged`, recording two failures each. Every
  "nothing was touched" claim in this suite rests on that one function, and a bug once made
  it silently vacuous (it compared resolved symlink paths, so every snapshot came back empty
  and every assertion passed).
- Two come from `RemoteAssertionsTests` in `RemoteTestSupport.swift`: a ref that really moved
  on the server, and a baseline with no refs, each recording one failure of
  `assertRemoteUnchanged` — the helper behind every "the server is byte-for-byte what the
  colleague left" assertion.
- Two come from `assertRecordPure` (`StashRecordTests`), the check that building a discard's
  record leaves your real index byte-identical with the same timestamp: an index rewritten
  with identical bytes, and a new branch.
- Three come from `assertWorktreeState` (`DiscardSupport.swift`), the lstat snapshot every
  discard and undo is checked with, which must see what a byte snapshot cannot: a changed
  executable bit, a retargeted link and an emptied directory.
- One comes from `Bystanders`: the unrelated file with both a staged and an unstaged layer that
  every discard must leave alone, its staged layer unstaged on purpose.
- Three come from the staging preimage check's `expectRefused`
  (`PartialStagingPreimageTests`): a patch on a fresh index, which really applies.
- Two come from `OperationStateTests`: `assertOperationUnchanged`, the fingerprint of a
  stopped operation (pseudo-refs, `*_MSG`, `AUTO_MERGE`, the `rebase-merge/` and `sequencer/`
  files, the unmerged stages, HEAD's commit and the branch it names, and the refs) that every
  conflict write, continue and skip test compares, made to fail by deleting `MERGE_MSG` and by
  HEAD naming another branch at the same commit.
- Two come from `WriteBaselineTests`: `assertOnlyThePathChanged`, which lets a conflict write
  change its own path and nothing else, made to fail by another changed file and by a changed
  `MERGE_MSG`.
- One comes from `UntouchedTests`: the `Untouched` capture the continue and skip tests use for
  "the stop is intact".
- One comes from `HistorySnapshotTests`: `HistorySnapshot.assertUnchanged` (the repository's
  state and the worktree's bytes), which every refused cherry-pick, revert, rebase and tag write is
  checked with, made to fail by a new branch.
- One comes from `GitLaunchLogTests`: `GitLaunchLog`, the git wrapper that proves a refusal
  launched no process at all (`assertNothingRan`), made to fail by a real `rev-parse`.
- Two come from `UpstreamTestSupportTests`: `assertConfigUnchanged`, which every refused or
  failed upstream, fast-forward and remote write is checked with, made to fail by a changed
  `branch.<b>.rebase` and by an empty baseline.
- One comes from `RemoteAdminTestSupportTests`: `refTips(under:)`, behind every "nothing fetched"
  and "nothing left" under a remote's prefix, made to fail by a ref created there.
- One comes from `NoURLRemoteTests`: git itself, handed an unconfigured remote name, pushes into
  a directory of that name — the hazard Gitter refuses — and `assertRemoteUnchanged` sees it.
- Six come from `CompareTests`: `assertNothingRan` made to fail by a comparison that really runs
  git (twice); the files, the diff and the count read **by name** after both branches moved, which
  follow the moved refs where the comparison's ids do not (three); and git's two-dot `log` under
  clock skew listing the merge base, which the symmetric walk Gitter uses does not.
- Three come from `WorktreeAddTests`: git adding a worktree inside the main one and creating a
  tracking branch for a remote-only name (R17) — both refused by Gitter before git runs — and the
  launch log made to fail by a `worktree add` that really ran.
- Twenty-four come from `WorktreeRemovalTests`: for every refusal that guards a silent deletion, raw
  `git worktree remove` deletes what Gitter protects — the worktree it is run from, one mid-rebase,
  -merge or -bisect (one per operation), an assume-unchanged and a skip-worktree edit, a repository
  nested in an ignored folder, one spelled `.GIT`, the contents of a `.git` folder `status` skips
  (one per spelling), the files around an unreadable folder, an edit a lying `core.fsmonitor`
  hides, an ignored file swapped for another of the same count (with the count-only compare that
  misses it), an untracked file under `status.showUntrackedFiles=no`, and a commit only the
  worktree's own `refs/worktree/save` holds — unreachable afterwards, on a branch worktree, a
  detached one, a missing one and in a reftable repository; plus the count-only compare that misses
  stranded commits swapped for others of the same count; plus the launch log made
  to fail by a `worktree remove` that really ran, a worktree off the list that is not a removed one
  (a folder git could not delete, and one replaced by a link), and `rev-list --all` counting the
  worktree being removed (R22).
- Twelve come from the hang guards that replaced wall-clock bounds (milestone E1). A
  time-limit failure cannot itself be a known issue, so each control cancels its waiter and
  shows the stuck call reported as "never came back". Three are `TimeLimitSupportTests`, on
  `CallUnderTest`, the wait every guarded call goes through: a call that never returns, a wait
  started after the cancel, and the first of two waits on one call (the second still gets the
  answer). Nine stand for a `.timeLimit` in `StreamingRunnerTests`, `FetchTests`, `PushTests`
  and `LeasePushTests`: the 300-cancel stress loop, a call that waits out a child ignoring
  SIGTERM (two shapes), one the abandonment never ends (three), and a fetch, a push and a force
  push the cancel did not stop.
- One comes from `aDeliverySpreadOverMoreThanThreeSecondsFailsTheBound`: the stderr delivery
  bound, measured on the pipe's own queue, fails on pieces 3.2 s apart.
- One comes from `withoutAForkTheStormsProofFails`: the fork-storm test proves its race by
  counting the SIGKILLs the runner sends a reaped leader's group, and a leader that forks
  nothing gives none.
- Three come from the runner's escalation in `StreamingRunnerTests`: a reap recorded only
  after the call came back leaves a helper that ignores SIGTERM running (the residual the
  "Own the reap" gap names), and an escalation one grace early and one past the
  margin each fail the latency check, which is taken on the runner's own clock.
- Four come from the scoped process checks (`OwnProcessTests`, `StreamingRunnerTests`): a leak
  check fails on a process of the test's still running, a cleanup whose query fails is
  recorded rather than swallowed, and the stress marker that outlives its SIGTERM is killed by
  its group — two of them, since milestone E3: the wait for its reap, now on `NOTE_EXIT`, is
  reported as never having come back when the test is cancelled, and the marker is named as having
  outlived its SIGTERM.
- One comes from `ProcessExitTests`: `waitForExit`, the shared wait on kqueue's `NOTE_EXIT`, on a
  process that never exits is reported as never having come back once the test is cancelled.
- Twenty-two come from `ConfigCountTests`: the cross-check every row of `GIT_CONFIG_COUNT`'s table
  goes through, which asks the real git how it reads the value, catches a parse that is not git's —
  Swift's `Int(_:)`, the parse before E3, disagrees with git on twenty-two rows (a leading space, a
  count git refuses, which that parse read as 0, a count over `INT_MAX`, a negative that wraps). Only
  the comparison's own failures are the known issue: anything else the cross-check records fails.
- Two come from `UpstreamStateTests`: `TestRepo.upstream(of:)` treats a branch that does not
  exist, and one whose name is only a prefix of another's, as a failure rather than "no
  upstream".
- Two come from `WorkingCopyBackendTests`: a `restore` that recurses into a registered
  submodule really loses the work inside it — the hazard the unstage's
  `--no-recurse-submodules` keeps away, so the fixture can show it.
- One comes from `CommandLogTests`. The control expects an entry in a recording log that was
  never passed to the backend. The redaction regressions exercise quoted and malformed URL
  userinfo, SSH denial text, argument roles and preservation of paths and revisions.
- Two come from `CommitSearchMatcherTests` (milestone F1): `theHelperCanFail`, the matcher given a
  query its message does not hold; and `theComparisonCanFail`, the seeded differential loop run
  against a comparator that is wrong for any query holding a Greek final sigma, which must report
  disagreements.

The list accounts for 110 of the 111 expected failures.

`GitterTests` reports **fifty-eight known issues** of its own, as deliberate. The list below accounts for fifty of them; eight are not yet itemized. `WorktreeHeldSwitchTests`
shows that the operation gate alone lets a branch another worktree holds through, which is why
the switch asks about the hold first. Three come from `DefaultsIsolationTests`: the check that
the real defaults are unchanged fails when a store writes the domain it watches (a scratch
suite standing in for the real one), directly, inside a test's scope, and in a test that writes
and then throws. Twelve are the controls of the helpers added in milestone E2:
- Nine come from `ScratchGitTests`: a config include from outside the repository is caught by the
  isolation check; `waitUntilIdle` on a store held busy and on a stuck refresh is reported as
  "never came back" instead of freezing; a failed open is recorded instead of hanging; the shared
  hang guard reports a stuck call; a transport that never starts, a condition that never holds, a
  lane that never frees and a store that never leaves the registry are each caught by the waits
  built on `waitUntil`.
- One comes from `HarnessControlsTests`: the control modifier applied outside the control's
  `.disabled` reads the control as enabled.
- One comes from `DebugLaunchGuardTests`: a `linkedRepo` that is a plain directory and not a link
  to the repository is another path.
- One comes from `OpenRoutingTests`: before the launch has taken it, an open is held, not handed to
  the window opener.

Nineteen come from milestone E3:
- Five come from `ModalAlertTests`: a test expecting the alert to have run by the time `raise`
  returns fails, since it is raised from a timer; the
  modal-panel spin the tests use cannot run a main-queue block, nor fire a timer added in `.default`
  alone (why the alert's timer is in both modes); under an alert run from a main-queue block,
  `QuitGuard`'s old form, no other main-actor job runs; and a timer added in `.common` does run
  inside a menu's tracking (`.eventTracking`), which is why the alert's is not.
- One comes from `QuitEventReplyTests`: a called-off quit answers −128, so a test expecting 0 fails
  against the recording fake.
- Five come from `TestBackendTests`: a call keyed by another method's name is recorded; the call log
  holds no call the store never made, and not in the reverse order (two); the hooks run before, then
  after, whatever order they were added in; a hold nobody releases is caught by the hang guard; and
  a store whose push is still held never settles (`waitUntilSettled`, the teardown's wait).
- Six come from `HiddenWindowTests`: the recorder of a hidden window's AppKit calls records nothing it
  was not asked (two); a hidden store whose alert closed it, judged by its window alone, would be told
  twice under a held quit; the hidden ending's alert gives Return to Show alone, not to Close nor to a
  button given Escape (two); and one is a known defect, not a control — a store closed through E2's
  path in the middle of a commit stays mutating (a known defect), now reachable only when a
  window was never attached.
- One comes from `StagedSideTests`: setting the side and then the path, the old two steps, loads the
  same diff twice.

Six come from milestone P1: `LogFileWriterTests` expects six rotated files where five are kept in
all, so four are rotated, and an idle writer's bounded flush to have timed out, and its wait for the
queue (`settle`) on a writer stuck on a hung write is reported as never having come back; `AppLogTests` expects
a banner's line from a store that was not given the recorder, and a window's close line where no quit
began; `LogLineTests` expects a backslash kept as it is, where it is doubled.

Seven come from the window polish: `AppIconTests` looks up an icon the bundle does not have and an
icon name its `Info.plist` does not give (two); `SplitViewAutosaveTests` expects the outer split
view, the sidebar's, where the one a pane sits in is the nearest, expects a split view that already
has an autosave name to be the one it names, expects a name to be given under the test host, and
expects a hosted view told it is not under the test host to give none (four); and
`CommitSelectionTests` expects the history table's write to leave the selection alone with no
comparison up (one).

Two come from milestone N1, both in `SidebarStoreTests`: the comparison of the defaults before and
after opening a repository fails when the sidebar's folding is then saved, which proves "opening
writes nothing" can fail; and the comparison of a repository's saved entry before and after a click
that changes nothing fails once a real fold is written, which proves "a no-op click writes nothing"
can fail.

Deleting any of them would take the proof away and the suite would go on looking green.

## Syntax colours

Diffs and Resolve Conflicts colour code with Tree-sitter (milestone S1). `Syntax/` is a local
SwiftPM package, `GitterSyntax`, and nothing outside it imports the binding. It holds the language
detection, one highlighter per language with its compiled query cached, and `SyntaxKind`, the
small set of kinds the captures of every grammar are mapped to. The app turns a kind into a colour
(`SyntaxPalette`, one asset-catalog colour per kind, light and dark) and puts it on the text:
`DiffSyntax` and `RepositoryStore+DiffSyntax` for the diff, `ResolverSyntax` for the three columns.
Parsing and queries run off the main actor, after the diff or the columns are already on screen, so
nothing appears later than it did before; each result is checked against the generation, selection
and text it was read from, and a line whose text is not the line that was parsed stays plain.

**Exact pins, and why some are older.** Every package in `Syntax/Package.swift` is pinned with
`exact:`, so each resolve gives the same code without a committed `Package.resolved`: swift-tree-sitter
0.25.0, the tree-sitter core 0.25.10 and the 18 grammar packages. No pin may be raised without
building and running again, because the newest release is not always the one that works under Xcode:

- the newer python, javascript, css and yaml manifests decide whether to include `scanner.c` with a
  relative `fileExists`, so under Xcode they drop it and fail to link;
- tree-sitter-c 0.24.1's manifest is invalid;
- tree-sitter-yaml carries a test-suite submodule, which a resolve would fetch;
- tree-sitter-swift is the `0.7.4-with-generated-files` tag, because plain 0.7.4 has no `parser.c`.

Some highlight queries only add to another grammar's, so they are joined: SCSS to CSS's, TypeScript
and TSX to JavaScript's (TSX also takes JavaScript's JSX patterns), C++ to C's. The queries are SwiftPM
resource bundles in `Gitter.app/Contents/Resources`, found by `Bundle.main`, not by the binding's own
lookup. tree-sitter-kotlin's `highlights.scm` is adapted from nvim-treesitter's (Apache-2.0), so
`Gitter/Acknowledgements.txt`, which ships in Resources, carries the licence of every package, the
ICU licence of the `utf8.h` and `utf16.h` the core compiles (`lib/src/unicode/`), and that notice, and
About Gitter points at it.

**The resolve step, and no network in packaging.** Resolving fetches the packages from GitHub, so it
is a step you run, once, and again only when a pin changes (it needs the network; the Kotlin grammar's
history is about 470 MB, so the first run takes a while):

```sh
xcodegen generate && xcodebuild -resolvePackageDependencies -project Gitter.xcodeproj -scheme Gitter -clonedSourcePackagesDirPath .build/SourcePackages
```

Every build, test and packaging command after that adds `-clonedSourcePackagesDirPath
.build/SourcePackages -disableAutomaticPackageResolution`, and the gates run with `GIT_ALLOW_PROTOCOL=file
GIT_SSH_COMMAND=/usr/bin/false GIT_TERMINAL_PROMPT=0` as well, so nothing can reach the network.
`scripts/package.sh` passes the same flags and, with `.build/SourcePackages` missing, stops before
building and prints the resolve command.

**The 18 languages.** The file name's last extension decides first, in any case; then the whole name
for a few well-known ones; then a `#!` first line, directly or through `env`. This is what
`SyntaxLanguage.detect` does:

| Language | Grammar | Extensions | Also detected by |
|---|---|---|---|
| Swift | `tree-sitter-swift` | `.swift` | |
| Python | `tree-sitter-python` | `.py` `.pyi` `.pyw` | a `python*` shebang |
| JavaScript (and JSX) | `tree-sitter-javascript` | `.js` `.mjs` `.cjs` `.jsx` | a `node` shebang |
| TypeScript | `tree-sitter-typescript` | `.ts` `.mts` `.cts` | |
| TSX | `tree-sitter-typescript` | `.tsx` | |
| JSON | `tree-sitter-json` | `.json` `.jsonc` `.json5` | `.babelrc`, `.eslintrc` |
| HTML | `tree-sitter-html` | `.html` `.htm` `.xhtml` | |
| CSS | `tree-sitter-css` | `.css` | |
| SCSS | `tree-sitter-scss` | `.scss` | |
| Markdown (blocks only) | `tree-sitter-markdown` | `.md` `.markdown` `.mdown` | |
| YAML | `tree-sitter-yaml` | `.yml` `.yaml` | |
| Shell | `tree-sitter-bash` | `.sh` `.bash` `.zsh` `.command` | `sh`, `bash`, `zsh`, `dash` and `ksh` shebangs; `.bashrc`, `.zshrc`, `.profile`, `.bash_profile`, `.zprofile` |
| C | `tree-sitter-c` | `.c` `.h` | |
| C++ | `tree-sitter-cpp` | `.cc` `.cpp` `.cxx` `.c++` `.hh` `.hpp` `.hxx` `.h++` `.ipp` `.tpp` | |
| Go | `tree-sitter-go` | `.go` | |
| Rust | `tree-sitter-rust` | `.rs` | |
| Ruby | `tree-sitter-ruby` | `.rb` `.rake` `.gemspec` `.ru` | a `ruby` shebang; `Gemfile`, `Rakefile`, `Podfile`, `Fastfile` |
| Java | `tree-sitter-java` | `.java` | |
| Kotlin | `tree-sitter-kotlin` | `.kt` `.kts` | |

**Limits.** A file over 1,000,000 bytes or 20,000 lines, one whose language is unknown, a parse that
passes 0.5 seconds, and a line that is not the line it was coloured from (Git LFS pointers, clean
filters) stay plain. So does a line over 2,000 UTF-16 units (`SyntaxHighlighter.maxLineLength`), in
the diff and in every column, while the rest of its file colours: its colours would go on on the main
actor, one run per token, and a minified line has hundreds of thousands (about 2.7 µs a run, so about
3 ms for a line at the cap with a token every two units, measured `-O`). The query that follows the
parse has no time limit of its own: the binding's only bound is `QueryCursor.matchLimit`, and past it
tree-sitter abandons matches without a way for the binding to tell, which could colour a node by a
less specific pattern instead of leaving it plain. Embedded languages — JavaScript and CSS in HTML, code in Markdown fences — and
Markdown's inline styling are not coloured. Resolve Conflicts' own edit limits (5,200 lines or 370 KB)
do not change: Ours and Theirs are coloured as read-only text, and the editable Result is recoloured
150 ms after its last change and never while an input method is composing.

**Colours.** Xcode's Default (Light) and Default (Dark) values, moved toward the text colour only
where a contrast check needed it: at least 4.5:1 on an unselected diff line and on every Resolve
Conflicts tint and word mark, and at least 3:1 on a selected diff line. Comments are the exception:
they keep Xcode's values so that they recede as they do in Xcode, with a floor of 3:1 on every
background (plain, tinted, word-marked or selected). Light uses Xcode's value. Dark uses .561 .598 .640, thirteen
0.02 steps toward the text colour. On macOS 27.2.1 this gives 3.04:1 on a selected green line,
up from 2.95:1 at twelve steps. The
tests read the contrast from the asset catalog. Only the colour of code characters changes: tints, word marks, selection,
fonts and row heights do not.

**The gates.** Each ends a task and runs with no network: `bash scripts/test-gitcore.sh`; the
scheme's `test` (command under "Tests"); a Release build with zero compiler warnings; the app's
preferences and `~/Library/Logs/Gitter` unchanged after the tests; `ProcessRunner.swift` unchanged
against `v0.2.0`; and no planning files tracked.

## Project layout

Every `.swift` file in the two product targets and the test-support library beside GitCore — 264
of them, which is what `find GitCore/Sources Gitter -name '*.swift' | wc -l` prints — with the ones
inside `Models/`, `Parsers/` and `Views/` named in prose rather than one per line. The 242 test files
(148 in `GitCore/Tests`, 94 in `GitterTests`) and `GitCore/Package.swift` are summarised rather than
listed, which is also why the check is that command and not a bare `find . -name '*.swift'`:
that one reaches them too, and the generated sources under `.build` as well.

```
GitCore/                  SwiftPM package, no SwiftUI dependency
  Sources/GitCore/
    GitBackend.swift            Read-only protocol: snapshot, log, refs, diffs
    GitWorkingCopyBackend.swift Staging/commit/amend protocol and its contract
    GitBranchBackend.swift      Branch/merge/abort protocol and its contract
    GitRemoteBackend.swift      Fetch/push/lease/rebase protocol and its contract
    GitStashBackend.swift       Stash list, push and apply protocol, its outcomes and refusals
    GitConflictBackend.swift    Read a conflict, resolve/take/delete/keep, Mark Resolved, Reopen;
                                ConflictError, ConflictReceipt, ReopenedFile
    GitOperationBackend.swift   Progress, the pending message, the operation's paths, Continue,
                                Skip and their readiness, halted and stale ranges
    GitHistoryBackend.swift     Cherry-pick, revert and rebase onto a target: plan, then run
    GitTagBackend.swift         Tag names, create, compare-and-delete and restore, push one,
                                leased remote delete; TagNameProblem, TagReceipt, TagOperationError
    GitRemoteAdminBackend.swift Prune and gone branches, fast-forward and upstream of a branch,
                                add, set-url, rename and remove a remote
    GitCompareBackend.swift     Compare two branches: counts, lists, merge bases, the changes
    GitWorktreeBackend.swift    List worktrees, their changes, the removal check, add and remove
    CommitSearchMatcher.swift   Message, Author or ID matching done in the app: one phrase, blank
                                runs as one space, Unicode case folding (a byte fast path over
                                plain scalars, the Unicode way for any other), the id form (4 to
                                40 hex characters)
    DiscardTypes.swift          DiscardRequest, DiscardReceipt, the refusals and undo outcomes
    Trasher.swift               Moving an untracked item to the Trash and back
    GitError.swift              commandFailed, launchFailed, and the two pre-flight refusals
    CommandLog.swift            The sink every git call is reported to once, after it ended:
                                CommandLogEntry (redaction and truncation), NoCommandLog
    DiagnosticRedaction.swift   Redacts userinfo in complete addresses, Git arguments and prose
    FetchRefspec.swift          Which configured fetch refspecs write outside refs/remotes/
    BranchOperationTypes.swift  MergeMode, MergeOutcome, BranchDeletion, the typed refusals
    RemoteOperationTypes.swift  PushOutcome, PushResult, RebaseOutcome, RemoteOperationError,
                                PullPlan, PushTarget (where a push goes), StopClick
    CLIGitBackend.swift         The implementation over /usr/bin/git, plus
      +WorkingCopy.swift          staging (and its preimage check), commit, amend (and the
                                  amend-mid-operation refusal)
      +Environment.swift          rerere turned off through the environment, for every apply
      +Stash.swift                the stash list, an entry's contents, push, apply by object ID
      +StashRecord.swift          the path-limited record in a temporary index, and stashPaths
      +ClipboardPatch.swift      checks a clipboard patch and applies it to the worktree
      +ClipboardDiffExport.swift exports the whole patch for the selected diff view
      +WorkingCopyClipboardDiff.swift
                                  compares the working copy with HEAD using a temporary index
      +Discard.swift              discard and its undo, including line patches
      +Pathspecs.swift            path lists in a pathspec file, reads in batches
      +ConflictRead.swift         the two rebuilds, the whole-file kinds, what git wrote,
                                  `AUTO_MERGE`'s staleness, canReopen, reopenedFile
      +ConflictWrite.swift        resolve, take, delete, keep, Mark Resolved, Reopen
      +Continue.swift             progress, the message, operationPaths, Continue, Skip,
                                  halted and stale ranges
      +ContinueMessage.swift      the pure message helpers: the merged name, the message file,
                                  comments and their character, scissors, empty after cleanup
      +Branches.swift             create, switch, detach, track, rename
      +BranchDelete.swift         `branch -d`, and `-D` only against an expected tip
      +Merge.swift                the three merge modes and the name/tag comparison
      +Abort.swift                the five `--abort`s and `reset --merge`
      +Operation.swift            which of the six operations is part-way through
      +Remotes.swift              fetch, commit lists, the "held only there" count
      +Push.swift                 push, publish, the leased force push and delete
      +Rebase.swift               the pull's rebase, the rebase-onto plan and run, and what a
                                  stopped one means
      +History.swift              the cherry-pick and revert plans, the run and its read-back
      +Tags.swift                 tag names, create, delete, restore, the remote read, push and
                                  leased delete, the remotes that fetch no tags
      +Prune.swift                the dry-run listing, the stranded union, kept branches, the
                                  per-ref compare-and-delete, gone branches
      +Upstream.swift             fast-forward of a branch that is not checked out (and the
                                  worktree scan), set and unset upstream with the read-back
      +RemoteAdmin.swift          remote names, URLs as configured, add, set-url, rename, the
                                  removal impact and remove, each failure read back
      +Compare.swift              the tips resolved once, the count, the two lists over the
                                  symmetric range, merge bases, the changes from the merge base
      +Worktrees.swift            the list, changes, the removal check (the walk, the forced
                                  settings), add and remove, each read back
      +BranchActivity.swift       the HEAD reflog's switch targets and each local tip's date
      +Search.swift               commit search: one `log` read per mode, File's order read
    ProcessRunner.swift         Process spawning with LC_ALL=C and captured stderr
      +Streaming.swift            the cancellable runner: progress, SIGTERM then SIGKILL, and
                                  whether git exited or was killed
    GraphLayout.swift           gitk-style commit lane assignment
    PatchBuilder.swift          Builds a hunk- or line-level patch from a parsed diff, with
      +Markers.swift / +Paths.swift
    Models/                     RepoSnapshot, Commit, FileStatus, Diff, Branch (and Tag), Graph,
                                Remote, Stash, Conflict, OperationProgress, History,
                                RemoteAdmin, Compare, Worktree (with WorktreePaths),
                                BranchActivity (with ReflogSwitchParser), CommitSearch,
                                ClipboardPatch, ClipboardDiffExport
    Parsers/                    Status, Log, Ref, Diff (+Paths), BranchRefusal, Remote,
                                PushPorcelain, RemoteFailure, StashList, StashFailure,
                                Conflict and WorktreeList parsers, and GitLines (git's output
                                split at the newline byte)
  Sources/GitCoreTestSupport/   The test-support library both test targets import, never the
                                app, with no GitCore dependency: CallUnderTest, StuckCall and
                                neverCameBack (TimeLimitSupport), TestGitEnvironment.isolated,
                                waitForExit (ProcessExit, kqueue's NOTE_EXIT)
  Tests/GitCoreTests/           150 suites; ForceFlagScanner(+Lexing) is the force-flag grep

Gitter/                   macOS app (SwiftUI)
  GitterApp.swift            App entry point, `AppModel` (the window registry), the menus
                              (File, Repository, Remotes, Quit), Open Recent, the quit Apple
                              Event and the Finder and Dock hooks (`AppDelegate`)
  RepositoryWindow.swift     What a window shows (`RepositoryWindow`) and the window's view,
                              which owns its store and takes the launch
  WindowRegistry.swift       Every window's store: open routing, the reopen list, closing a
                              window, hiding one still working and its ending (HiddenEnding),
                              the launch plan
  WindowCloseProxy.swift     The window delegate that answers a close: hide a busy window,
                              ask about the window's changed drafts first, forward everything
                              else to SwiftUI's own delegate
  RepositoryStore.swift      @Observable @MainActor store: snapshot, selection, mutation claim
                              and the result it publishes for a pending quit
  RepositoryStore+Opening.swift   Opening a repository, checking git is there
  RepositoryStore+Refresh.swift   Debounced, coalesced snapshot reloading
  RepositoryStore+Detail.swift    Loading the detail pane's files and diff
  RepositoryStore+ClipboardDiff.swift   Copying diffs, previewing pasted patches and applying them
  RepositoryStore+Staging.swift   Stage/unstage whole files, hunks and lines; `mutate`
  RepositoryStore+Commit.swift    Commit, amend, and the amend gates
  RepositoryStore+WorkingCopyState.swift  Derived staged/unstaged state and button titles
  RepositoryStore+Branches.swift  Switch, track, detach, create, rename, merge
  RepositoryStore+BranchSheets.swift  Opening the sheets, delete, abort, name validation
  RepositoryStore+BranchState.swift   HEAD, refs and what is allowed right now
  RepositoryStore+Errors.swift    Turning a refusal into the sentence the banner shows
  RepositoryStore+Remotes.swift   The network lane: fetch, pull, push, cancel, blocked reasons
  RepositoryStore+RemoteSheets.swift  Pull, publish, force push and delete-on-remote sheets
  RepositoryStore+Notices.swift   The transient and the sticky notice, and their buttons
  RepositoryStore+Stash.swift     Stash, Apply and Keep Stash, post-apply list check and recovery by SHA
  RepositoryStore+Discard.swift   The discard sheet's model, the gates, discard and Undo
  RepositoryStore+StashAndContinue.swift  Which refusals a stash answers, and the retry
  RepositoryStore+Conflicts.swift The resolver: its document, the whole-file writes, Reopen
  RepositoryStore+Resolver.swift  Focus mode: the focused file, drafts with undo, takes and
                                  typing, Resolve File, next and previous across files,
                                  several files at once, drafts kept read-only after outside
                                  changes, the sidebar's counts
  RepositoryStore+DraftGuard.swift  Never losing a draft: the question before Gitter's own
                                  writes over a changed draft, Done over read-only ones, the
                                  drafts a window's close or the quit asks about
  RepositoryStore+Continue.swift  The operation bar, Continue, Skip, Stage All's question,
                                  the composer's prefill
  RepositoryStore+History.swift   The commit set, cherry-pick, revert, rebase onto: plan, sheet,
                                  run, notices
  RepositoryStore+Depth.swift     History's depth: load older commits, reveal one not loaded
  RepositoryStore+Tags.swift      New, delete, restore, push and remote-delete a tag; the
                                  deleted tags' receipts
  RepositoryStore+RemoteAdmin.swift  Prune, clean-up, push / fast-forward another branch,
                                  upstream, and the remote sheets: requests, gates, notices
  RepositoryStore+Compare.swift   Compare mode: the comparison, its staleness, Swap, Refresh,
                                  Done, the menus' reasons
  RepositoryStore+Search.swift    Commit search (F1): the bar's state, the debounced, cancellable
                                  read, Stop, Search Again, leaving, Show in History, the refresh
                                  hook, and what covers History
  SearchWording.swift        Every sentence commit search shows: the menu item, the bar, its
                             status line and failures, Show in History, the reasons it is off
  RepositoryStore+Worktrees.swift The worktree state, Open, Add and Remove (and Remove All
                                  Missing), the folder check, the held-branch reasons, the title
  SidebarFilter.swift        Which rows the sidebar filter leaves, and its words
  SidebarLayout.swift        What the sidebar lists, decided without views (N1): Recent, the
                              branch folders, the stashes shown and Show All, what a section
                              shows and its folded count
  SidebarWording.swift       The sidebar's sections (`SidebarSection`) and the words N1 added
  SidebarFolding.swift       Which sections, branch folders and remote groups are folded, one
                              defaults value per repository root
  RepositoryStore+Sidebar.swift  Recent, the filtered rows, the stash list, header counts and
                              what each section, folder and group shows — read by the view and
                              the harness log alike — and the folding setters (ignored while
                              filtering, the only writers)
  AutoFetchScheduler.swift   When the quiet automatic fetch runs (the store decides what it does)
  QuitGuard.swift            Quitting while a lane is busy, in any window: stop, or ask first;
                              before that, the question about changed drafts in every window
  QuitFlow.swift             Quit entry points, local wait and confirmation on the regular
                              run loop, then sheet dismissal and AppKit termination
  LocalQuitRequest.swift     Tracks the exact writes and their results across stores, retains
                              hidden result owners and coordinates admission of new work
  LocalMutationOutcome.swift  A local write's identity (repository generation and sequence),
                              result, recovery notice and follow-up confirmation
  LocalQuitPanel.swift       The modeless AppKit panel for the wait, results and recovery
  LocalQuitWording.swift     The panel's titles, actions and operation status text
  QuitEventReplies.swift     The quit Apple Event's held replies and the seam that answers them
  AppLog.swift               The diagnostics log at the composition root: the writer (none under
                              the test host), GitCore's sink and the stores' EventLog, the launch
                              header, Help › Show Logs
  LogFileWriter.swift        gitter.log on one serial queue: append, rotate, recreate, stop
  LogLine.swift              The log's words: the time, escaping, a git call's line and stderr
  AboutPanel.swift           Gitter › About Gitter's version, build and commit from Info.plist
  ModalAlert.swift           An app-modal alert raised from a run-loop timer, so other work goes
                              on under it
  RemoteActivity.swift       What the lane is running, a refused push, the progress relay
  RemoteWording.swift        Every sentence about the network, and making server text plain
  StashWording.swift         Every sentence about a stash and Stash and Continue
  DiscardWording.swift       Every sentence a discard, its sheet and its Undo show
  ConflictWording.swift      Every sentence of the resolver and its sheets; side labels
  Resolver/ResolverDocument.swift  The resolver's Result, pure: chunks, takes, typing,
                              the bytes written, leftover markers, undo (ResolverHistory)
  Resolver/ResolverShell.swift  Focus mode's shell decided without a view: the sidebar's
                              rows, the bars, the centre, Resolve File, Done, Escape
  Resolver/ResolverPalette.swift  The resolver's colours, one asset-catalog name per role,
                              for SwiftUI (ResolverColor) and AppKit (ResolverPalette)
  Resolver/ResolverLayout.swift  The rows, pure: Ours | Result | Theirs aligned row for row
                              with fillers, the sides' tints and word marks, the base strips;
                              the stages' work kept (Sides) and unchanged chunks' rows reused
                              (RowCache) across edits
  Resolver/WordDiff.swift    Word-level marks within a changed line, pure
  Resolver/ResolverAttributes.swift  The columns' text from the rows, pure: one paragraph
                              a row, fillers and the slot empty, tints and word marks as attributes
  Resolver/ResolverEditMap.swift  The Result's shown text mapped to the document, pure:
                              typing, the caret and the slot rule
  Resolver/ResolverColumnsHost.swift  The three columns in AppKit: rendering what changed,
                              typing through the map, the caret, undo to the store, one scroll
  Resolver/ResolverTextColumn.swift  A column's TextKit 2 text view, laid out from the top down
                              to the rows in view (a long jump over several turns of the run
                              loop), and its overlay: line numbers, bars, the outline, the slot
                              and its chips, the badges
  Resolver/ResolverGutterView.swift  The strips between the columns: bands and take buttons
  ContinueWording.swift      Every sentence of the operation bar, Continue, Skip and the
                              halted and stale ranges
  HistoryRows.swift          The commit table's rows, built once per snapshot, with the end
                             row and the graph column's width (H1)
  HistoryWording.swift       Every sentence of the cherry-pick, revert and rebase sheets,
                              refusals and notices
  TagWording.swift           Every sentence about a tag; the rows, the pills, the receipts
                              (DeletedTags) and the remotes seen holding a tag (RemoteTagsSeen)
  RemoteAdminWording.swift   Every sentence of remotes housekeeping: the sheets, the menus'
                              reasons, the notices and the half-done states
  CompareWording.swift       Every sentence of compare mode, its sheet and its menus
  WorktreeWording.swift      Every sentence about a worktree: rows, marks, menus, the Add and
                              Remove sheets, notices and partial outcomes
  Notice.swift               A notice's text, links and buttons, and the link extraction
  BranchSheet.swift          Which confirmation or form the store wants on screen
  CommitDraft.swift          The commit message + amend toggle being edited
  RepositoryWatcher.swift    FSEvents-based debounced refresh trigger, with the paths a linked
                              worktree needs (its git directory and the shared refs)
  OperationWording.swift     Every sentence the UI says about an operation in progress,
                              including the abort confirmation's five wordings
  DebugLaunchHooks.swift     Debug-only launch hooks for screenshot verification (see below),
    +Events.swift              posted clicks, keys and the responder dump
    +Branches.swift            the `GITTER_DEBUG_BRANCH_ACTION` step list
    +Quit.swift                its `quitevent` step
    +Stash.swift               its stash steps
    +Discard.swift             its discard steps
    +Conflicts.swift           its resolver steps
    +Continue.swift            its operation bar and composer steps
    +History.swift             its history and tag steps
    +RemoteAdmin.swift         its remotes housekeeping steps
    +Navigation.swift          its filter, sidebar, compare, worktree and window steps
    +Controls.swift            its sheet-control steps (`controls`, `press:`, `tick:`, `fill:`,
                               `choose:`)
    +Layout.swift              its window layout steps (`split`, `togglesidebar`, `resize:`,
                               `divider:`, `sidebarwidth:`)
  HarnessControls.swift      Debug-only: the registry sheets put their controls in, by label
  DebugLaunchGuard.swift     Debug-only: a scripted launch never reaches the last repository
  Views/                     MainWindow, SplitViewAutosave, SidebarView, SidebarMenus,
                              StashesSection, CommitListView, CommitGraphCell, DetailView,
                              StashDetailView,
                              WorkingCopyFileList, CommitComposerView, DiffView, DiffHunkView,
                              DiffLineSelection, Banners, BranchToolbar, BranchNameValidator,
                              BranchSheetHost, RemoteToolbar, TrackingBadge, CompareListView,
                              SearchListView (the bar and the results), CommitCapsules,
                              WorktreesSection,
                              ConflictCard, ResolverFocusView (focus mode: toolbar, sidebar,
                              headers, bars, bottom bar, the whole-file centre),
                              ResolverColumnsView (the columns, the whole-file sides),
                              ResolverKeyMonitor (Escape, ⌘Z and ⇧⌘Z in focus mode), OperationBar (with the
                              halted bar), KeepBranchList (with RefIDList, the ref and id list
                              both sheets share) and the sheets (NewBranch,
                              Rename, Merge, DeleteBranch, Abort, LeaveDetached, Pull, Publish,
                              ForcePush, DeleteRemoteBranch, Stash, Discard,
                              ReplaceHandEdited, MarkResolved, TakeForFiles, DiscardDrafts,
                              ReopenConflict, ContinueEmpty,
                              Skip, StageAll, HistoryAction, RebaseOnto, NewTag, DeleteTag,
                              DeleteRemoteTag, Prune, GoneBranches, Upstream, AddRemote,
                              EditRemoteURL, RenameRemote, RemoveRemote, CompareBranches,
                              AddWorktree, RemoveWorktree)

GitterTests/              The app's tests (Swift Testing, hosted by Gitter.app): wording,
                          notices and links, the discard (and its sheet's stale check) and
                          Stash and Continue decisions, the toolbar's activity reveal, the
                          resolver's offers, its Result (`ResolverDocument`), its rows
                          (`ResolverLayout`, `WordDiff`), the columns' host, focus mode's
                          shell (`ResolverShell`) and the questions before a draft is
                          dropped, the
                          operation bar's states and the prefill,
                          the history and tag wording, the commit set and the deleted tags'
                          receipts, remotes housekeeping's wording and menu reasons, the
                          no-URL gates, Copy URL's redaction, the banners' height, the
                          launch guard, compare's and the worktrees' wording and menu
                          reasons, the sidebar filter, layout, words and folding, a linked worktree's watched paths
                          and fingerprint, the worktree read's schedule, a held branch's
                          switch, the test-host check, and the scratch defaults every test
                          store is built on (`TestStoreSupport`, `DefaultsIsolationTests`);
                          and on isolated real git (`TestGitEnvironment` from the support
                          library, `ScratchRepo`, `StoreIdle`, `HeldTransport`, `TestBackend`):
                          stash retention, the stash and continue flows and an injected
                          failure, the window registry, open routing and the reopen list,
                          closing and hiding a window, requests during a change, `QuitFlow`,
                          `QuitGuard` and the quit event's replies, local write outcomes and
                          the local Quit panel's controls, `ModalAlert`, the
                          diagnostics log's events, and the harness's control registry; the
                          log's lines, file and About panel need no git
```

**Updates.** `UpdateChecker` (started from `AppModel.updates`) looks 10 s after launch and then
hourly, and checks when the toggle is on and a day has passed. **Gitter › Check for Updates…** is a
manual check; **Check for Updates Automatically** is the `updateCheckEnabled` default (absent means
on). `updateLastCheck` and `updateSkippedVersion` are the other two keys. Every check writes one
`update check (…)` line to the log, never a URL, header or body. The request is an ephemeral
`URLSession` with no cookies, credentials or cache, and a Release build has no `GITTER_DEBUG_` name.
Under the test host there is no checker, and a scripted Debug launch has one only when it names its
own feed (below), so nothing a script or a test does reaches GitHub.

## Debug launch hooks

`Gitter/DebugLaunchHooks.swift`, `DebugLaunchHooks+Events.swift`,
`DebugLaunchHooks+Branches.swift`, `DebugLaunchHooks+Quit.swift`, `DebugLaunchHooks+Stash.swift`,
`DebugLaunchHooks+Discard.swift`, `DebugLaunchHooks+Conflicts.swift`,
`DebugLaunchHooks+Continue.swift`, `DebugLaunchHooks+History.swift`,
`DebugLaunchHooks+RemoteAdmin.swift`, `DebugLaunchHooks+Navigation.swift`,
`DebugLaunchHooks+Search.swift`,
`DebugLaunchHooks+Controls.swift`, `DebugLaunchHooks+Layout.swift`, `DebugHostedReviewFixture.swift`,
`HarnessControls.swift` and
`DebugLaunchGuard.swift` exist only in Debug builds
(`#if DEBUG`, compiled out of Release) and drive the UI from environment variables, read once at
startup. They exist because the verification environment has Screen Recording but not
Accessibility, so nothing outside the process can click — without these, a diff can never be put
on screen from a script, and a focus bug can never be reproduced.

**The launch guard.** A launch with any `GITTER_DEBUG_*` variable set is a script's, and it never
reaches the repository you last had open: it does not reopen it, starts no automatic fetch
(unless `GITTER_DEBUG_AUTOFETCH` asks for one), opens `GITTER_DEBUG_OPEN` first, and runs no
selection, staging, click, key or step unless the repository on screen is that path (compared
with links resolved). Before this guard the app reopened the last repository and
a script's steps ran against whatever had loaded — measured with a scratch stand-in: a script
with no `GITTER_DEBUG_OPEN`, or whose own open failed, force-deleted a branch of the reopened
repository. Each refusal is logged as `BRANCH_ACTION launch guard: refused: …`, and the app then quits
by itself, through the same quit as ⌘Q (a refused step does the same, and so does a launch
whose repository has no snapshot loaded before the steps or before `GITTER_DEBUG_THEN`), so a
refused launch no longer waits for a watchdog. A scripted launch does not add the repositories it opens
to Open Recent. A scripted launch also keeps its windows out of the reopen list (`openRepositoryPaths`) and, in
a second window, acts only on a repository the launcher named (`GITTER_DEBUG_ALSO_OPEN`, below).
A launcher should still write `lastRepositoryPath` and
`autoFetchEnabled=false` (and read them back) before it starts the app, export the app's
defaults first and restore them afterwards — `defaults import` only merges, so the restore step
is: import the export, compare the key sets of the export and of the domain after the run, run
`defaults delete dev.penzin.Gitter <key>` for each key that was absent before (never delete the
domain), export again and `cmp` the two exports. The keys are not only the launcher's own:
AppKit writes its own, and a second window adds
`NSSplitView Subview Frames main-AppWindow-2, SidebarNavigationSplitView`; the first launch with a
repository open adds `NSSplitView Subview Frames CommitListDetail`, where the commit list / detail
divider is kept. The launcher also passes `-ApplePersistenceIgnoreState YES`, so a
launch that has to be killed — a refused one, or one whose quit a sheet held — cannot leave your
saved window state restoring to no window (B3 Task 4, measured). And it sets `GITTER_LOG_DIR` to a
folder in its own scratch directory (P1), where the launch's diagnostics log goes instead of
`~/Library/Logs/Gitter`; a scripted launch without it keeps no log at all, so a script can never
write your real one.

| variable | effect |
|---|---|
| `GITTER_DEBUG_SELECT_PATH=<path>` | select that file in the working copy |
| `GITTER_DEBUG_STAGED=1` | select it on the staged side instead |
| `GITTER_DEBUG_SELECT_COMMIT=<rev>` | select a commit (`HEAD` = the newest) and, with no `SELECT_PATH`, its first file |
| `GITTER_DEBUG_SELECT_LINES=3,4` | pre-select those line ids in the first hunk |
| `GITTER_DEBUG_APPLY=hunk:0` or `lines` | then stage/unstage that hunk, or those lines |
| `GITTER_DEBUG_WINDOW=1400x1400` | resize the window, past the screen if asked |
| `GITTER_DEBUG_OPEN=<path>` | the fixture: opened first, as "Open Repository…" would, and the only repository any hook acts on (the launch guard above), apart from the ones `GITTER_DEBUG_ALSO_OPEN` names. A failed open leaves nothing to act on, so every step is refused |
| `GITTER_DEBUG_ALSO_OPEN=<path>[:<path>…]` | the other windows' repositories: the only paths a `newwindow:` step may open, and, once a window shows one of them, repositories the guard accepts as that window's own. Any other path is refused |
| `GITTER_DEBUG_APPEARANCE=light\|dark` | force the app's appearance, so a screenshot pass can shoot both without changing the machine's setting |
| `GITTER_DEBUG_CLICK=x,y[:2\|:shift\|:right][;…]` | click those points, in points from the top-left of the *frontmost* window's content area — the sheet's own, while one is up; `:2` double-clicks, `:shift` shift-clicks, a `type=text` step types between two clicks, and `:right` posts a right-click, which is kept as a recorded negative result: it does not open a SwiftUI `.contextMenu` |
| `GITTER_DEBUG_KEYS=space,return,cmd+return` | then press those keys (`space`, `return`, `tab`, `escape`, `up`, `down`, `period`, `f`, `l`, `p`, `r`, `delete` (⌫), `q`, with `cmd+`/`shift+`/`opt+`/`ctrl+`; `cmd+q` reaches Gitter's own Quit Gitter item and quits as ⌘Q does, with a sheet up as well). A key with `cmd+` is dispatched as AppKit dispatches one — the window's views, then the main menu — because a *posted* command key never reaches a menu's key equivalent (measured: a posted ⌘R ran no Refresh) |
| `GITTER_DEBUG_TYPE=text` | then type that text into whatever has focus |
| `GITTER_DEBUG_DUMP_RESPONDER=1` | print the first-responder chain, the window geometry and whether the window is key to stderr, after every click and key; a count instead of `1` repeats the final dump that many times, 200 ms apart, which is how you tell "never focused" from "focused, then lost it" |
| `GITTER_DEBUG_BRANCH_ACTION=<step>[;<step>…]` | run branch actions and open their sheets (see below) — the sidebar's context menus are AppKit menus that in-process clicks cannot open |
| `GITTER_DEBUG_THEN=<step>[;<step>…]` | more branch steps, run **after** the clicks and keys — what a click on a toolbar button did: `idle;snapshot:after-click` |
| `GITTER_DEBUG_AUTOFETCH=<interval>[,<timeout>]` | run the automatic fetch every `<interval>` seconds instead of 10 minutes, stopping each one after `<timeout>` seconds (default 120) instead of 2 minutes — so a script sees several ticks. Every tick and every ending prints an `AUTOFETCH …` line, naming the store (`store 1`); `STORES built: <n>, registered: <m>` lines at launch and on every open event say how many stores were built and how many the window registry made — each window has one, so built and registered must be equal, and the line says so when a store was built outside the registry |
| `GITTER_DEBUG_QUIT_WAIT=<seconds>` | replaces the ten-minute bound for the local Quit wait and the remote quit alert's **Wait**, so a script can reach it with a held write |
| `GITTER_DEBUG_UPDATE_FEED=<url>` | the update checker's feed instead of GitHub's API: a `file://` path to a JSON file shaped like the latest-release answer, or an `http://127.0.0.1:<port>/` URL. Any other value (an empty one, a remote one) checks nothing rather than fall back to GitHub. With no such value a scripted launch has no checker, and the `update:` steps log `no update checker` and do nothing |
| `GITTER_DEBUG_UPDATE_VERSION=<v>` | the running version the checker compares with, instead of `CFBundleShortVersionString`; one that does not parse as a version leaves the checker with none, so nothing is offered |
| `GITTER_LOG_DIR=<dir>` | write the diagnostics log (`gitter.log` and its rotations) there instead of `~/Library/Logs/Gitter`; read only in Debug. A scripted launch without it writes no log |
| `GITTER_DEBUG_SNAPSHOT_DIR=<dir>` | where a `snapshot:<name>` step writes `<name>.png`: the window and any sheet on it, drawn by the app itself — no Screen Recording needed, and it works for a window on a Space nobody is looking at |

The branch steps run in order, each waiting for the mutation the one before it started:

| step | effect |
|---|---|
| `switch:<branch>` / `track:<remote>/<branch>` / `detach:<rev>` | move HEAD, through the same guards the menus use |
| `create:<name>[:<start>]` / `createswitch:<name>[:<start>]` | create a branch, optionally switching to it |
| `rename:<old>:<new>` | rename a branch |
| `delete:<branch>` | **acts**: `git branch -d`; an unmerged branch opens the confirmation instead |
| `forcedelete:<branch>` | **acts**: `-d` first, then `-D` from the warning it opened — the two steps a user takes |
| `merge:<branch>:<ff\|noff\|squash>` | merge in that mode, remembering it once the merge really runs |
| `abort` | open the abort confirmation and answer it |
| `confirmleave` | answer the "leaving a detached HEAD" confirmation a previous step opened |
| `wait:<seconds>` | hold whatever is on screen (fractions allowed), so a terminal can change the repository *underneath* a confirmation — the only way to check what a stale sheet does. Clamped to 0…120 |
| `sheet:new` / `sheet:rename:<b>` / `sheet:merge:<b>` / `sheet:delete:<b>` / `sheet:abort` / `sheet:pull` / `sheet:stash` | open a sheet without acting — `sheet:delete` reads the warning's count and tip instead of letting `git branch -d` refuse, so it never deletes anything; `sheet:pull` opens the pull sheet from the tracking on screen, without fetching; `sheet:stash` opens Stash Changes… without answering it |
| `fetch[:<remote>]` | fetch one remote, or all |
| `pull` / `pull:merge` / `pull:rebase` | pull; the two with a mode also answer the pull sheet if one opened |
| `push` / `publish:<remote>` | push, or publish — `publish:` answers the publish sheet with that remote when there are several |
| `forcepush` / `confirmforcepush` | open the force push sheet (only possible after a rejected `push`), and answer it |
| `deleteremote:<remote>/<branch>` / `confirmdeleteremote` | open the delete-on-remote sheet, and answer it |
| `cancel` | stop what the network lane is running, and wait for it to say so |
| `hostedFixture` | open GitLab fixture request !2461 in the guarded scratch window using the injected client (see below) |
| `hostedFixture:advance` | advance that fixture's head from `49cbe18` to `b70c3a9`, request a refresh through the store and wait for the read if the session can refresh |
| `hostedFixture:ledger` | print `hostedFixture mutations: …` for the injected client, including thread actions, draft saves/deletes and submissions |
| `start:<step>` / `idle` | run a step without waiting for its network lane, so the next steps run *during* it; `idle` then waits for the lane to free — a lane an automatic fetch holds does not count (below) |
| `stageall` / `commit:<subject>` | stage everything — during an operation, when files outside it would be added, it opens Stage All's question instead (`confirmstageall`) — and commit through the composer's own path |
| `snapshot:<name>` | draw the window into `GITTER_DEBUG_SNAPSHOT_DIR/<name>.png`. On macOS 26 the drawing leaves the sidebar blank and has no key-window chrome (dimmed toolbar buttons, grey traffic lights), so a picture for the public docs is cropped to what draws as on screen: `docs/screenshots/conflict.png` is the three columns, headers and bottom bar of Resolve Conflicts, cut out at 1,400 points wide from a 1,641×790 window |
| `panelsnapshot:<name>` | find the visible panel that is neither a sheet nor the app-modal alert — the About panel, after `menuitem:Gitter:About Gitter` — log its text fields and draw that panel's own window into `GITTER_DEBUG_SNAPSHOT_DIR/<name>.png` (`snapshot failed: … (no panel)` without one) |
| `open:<path>` | open that repository in this window as "Open Repository…" does — mid-script, e.g. while a push is running. The launch guard refuses every step after it unless the path is one `GITTER_DEBUG_ALSO_OPEN` names |
| `newwindow:<path>` / `inwindow:<n>` | open `<path>` in a window of its own, as Open Recent or a Finder open does (or bring the window already showing it to the front), wait for its first snapshot and list every registered store with `[target]` and `[key]` marks (and `(hidden)` or `(closed)`), then `NSApp.windows: <n>, on screen: <m>` — a window closed for real leaves that count; refused, and the app quits, unless `<path>` is one of `GITTER_DEBUG_ALSO_OPEN`'s. `inwindow:` makes the n-th store (1-based, in the order made) the **target**. Every step acts on the target — the first window's store until `inwindow:` — and its guard, wait and result line are the target's; so are `snapshot:`, `views` and the title lines, which draw and read the target's window. The menus act on the **front** window, and `menu:` says which |
| `closewindow` | close the target's window as a user does (`performClose`, what the close button, ⌘W and File › Close send) and log `closewindow: hidden \| closed \| <store> \| windows on screen: <n> of <m>`: `hidden` when its work keeps it (a write on its lane, a change running), `closed` otherwise. A hidden window's store is still the target, so `inwindow:`, `newwindow:` and the alert steps go on; after a real close the launch guard refuses the next step (`the window is closed`) and the app quits. A window with changed drafts asks about them first, as an alert on the window that `alert` and `alertbutton:Cancel` / `alertbutton:Discard and Close` answer |
| `controls` / `press:<label>` / `tick:<label>[=on\|off]` / `fill:<label>=<text>` / `choose:<label>=<option>` | drive the target's sheet through its own controls: each sheet registers its buttons, toggles, fields and pickers by the label on screen (a field's or picker's without its colon) in a Debug-only registry, so a step runs exactly what the control does. `controls` logs `control: <kind> "<label>" = "<state>" [enabled\|disabled]` for each (a picker's with `[options: a\|b]`) in the order their views registered, `control: none (store N)` when there are none; the others split the label from the value at the first `=` (a `fill:` text may hold `=` and `:`, never `;`; a bare `tick:` is on). Each sleeps 300 ms (the time a sheet takes to re-register), then waits up to 5 seconds for exactly one enabled control of that kind and label — a sheet still appearing, a name still being checked — and logs `control: pressed "…"`, `ticked "…" on`, `filled "…" = "…"` or `chose "…" = "…"`, or `control refused: <kind> <why>` (not on screen, more than one, disabled, or a value it does not take; an option label two options share is ambiguous) and runs nothing. A control is the sheet's it was drawn in, so one still being dismissed cannot be pressed. Every sheet registers Cancel and its default or destructive button; Keep All, Keep None and each keep box and name (Prune, Remove Remote, Remove Worktree), Add Worktree's kind, branch, name and folder, Compare's branch lists, Stash's options, Clean Up Gone Branches' rows, and Add Remote, Edit URL and Rename Remote's fields are fully covered. A Choose… folder panel stays the panel's: fill the folder field instead. The `confirm…` steps and `prefill:` stay |
| `menu:<title>` | log every item of that main-menu menu — title, shortcut, enabled — as it would be when opened, then `front window: store N <repo>[, sheet up]` (the window the menus act on); a script cannot open a menu. The menus follow the front window, so when no Gitter window is key the step first brings the app to the front, as the click hooks do — a scripted launch with `menu:` or `menuitem:` comes to the front on your screen. As the **very first** step it can read stale state (seen: every item `enabled=false` before the first snapshot had loaded), so put `wait:1` before it |
| `views[:<class>]` | log the window's view tree with frames in click coordinates; a toolbar item is a `ToolbarItemHostingView`, above the content area (negative y) — the centre of its frame is where `GITTER_DEBUG_CLICK` aims |
| `badges` | log what each local branch's tracking badge draws, its tooltip and its VoiceOver text — the snapshot cannot draw the sidebar |
| `copyurls` | for every configured remote, take the items its sidebar menu offers ("Copy URL", "Copy Push URL"), copy each through the menu's own call onto a *private* pasteboard and log `copy <remote> "<title>": <raw address> -> <what was copied>` — how the credential redaction is checked. It prints the raw address, so point it only at scratch remotes |
| `autofetchfailed:<reason>` | set the failure the Fetch item's quiet mark stands for, without waiting for a real automatic fetch to fail |
| `menuitem:<menu>:<title>` | choose that main-menu item (`NSMenu.performActionForItem`) — how "Fetch Automatically" is toggled; `menu:<title>` a second later shows its tick as `state=on`. Like `menu:` it brings the app to the front first, and the item acts on the **front** window's store, while the step's wait and result line describe the target |
| `quit` | request Quit as ⌘Q does through `QuitFlow`. The steps after it run while Quit is held. With the Quit panel as the only visible modeless panel, use `start:panelsnapshot:waiting` while Git is held, then `idle;panelsnapshot:result` after releasing it. Use `alertbutton:<title>` to press a button. For a running push, use `start:push;wait:1;quit;wait:1;start:snapshot:alert;alert;alertbutton:Wait`. `QUIT …` lines record the decision. After any local wait and its confirmation, changed drafts are counted across windows (`quit: 1 conflicted file(s) with changes, asking`) and `alertbutton:Cancel` / `alertbutton:Discard and Quit` answer that alert |
| `quitevent` | quit as the Dock, a logout or a shutdown does: send the quit Apple Event (`kCoreEventClass`/`kAEQuitApplication`) from a background thread, wait up to 30 s for the reply and log `quit event reply: <keyErrorNumber>` — −128 once the quit is called off, 0 when it goes ahead — or `quit event send failed: <error>`. The next step does not wait for the reply: `start:push;wait:1;quitevent;wait:1;alert;alertbutton:Don't Quit`. The event goes to the app's **own Apple Event Mach port** (`AEGetRegisteredMachPort()`), never to its pid or `kCurrentProcess`: sent that way it is handled on the sending thread, where AppKit answers −128 without asking anyone and Gitter's handler traps on `MainActor.assumeIsolated`; to the Mach port it arrives through the main run loop as the Dock's does (measured in a probe app) |
| `notice` | log both notice slots, the transient one and the sticky one: each one's text, links and button titles |
| `openlink` | press the sticky notice's **Open** through the store's own call, with an opener that only logs `openlink: <url>` — the harness never starts a browser |
| `stash:<msg>[:u]` / `stashpaths:<p,p>:<msg>` | **acts**: Stash Changes… with every change (`:u` ticks "Include untracked files"), or as if those files were selected with "Selected files" — the sheet, then its Stash. An empty `<msg>` is git's default (all changes) or the files' names (selected) |
| `stashes` | log the list: `stash@{n} <sha> <kind> branch: … untracked: … message: …` |
| `selectstash:<n>[:<path>]` | show the entry at position n in the detail pane, and that file's diff; logs its tracked and untracked files |
| `apply:<n>` | **acts**: the row menu's **Apply and Keep Stash** for the entry at position n, which the store applies by SHA |
| `noticeapply` | press the sticky notice's **Apply and Keep Stash** through the store's own call. Logs the offered SHA and its captured position, or `noticeapply: no Apply and Keep Stash` |
| `discard:<path>` / `discardstaged:<path>` / `discardall` | open the unstaged row's "Discard Changes…" (or "Move to Trash…" for an untracked path), the staged row's "Discard Staged and Unstaged Changes…", or the header's "Discard All…" — the sheet only |
| `discardhunk:<n>` | open the discard sheet for hunk n of the diff on screen: "Discard Hunk…", with `GITTER_DEBUG_SELECT_LINES` "Discard N Lines…", or "Discard File…" where that is what the hunk offers; logs the offer first |
| `confirmdiscard` | **acts**: the discard sheet's destructive button, for the model the sheet shows |
| `discardstale` | log whether the discard sheet on screen is out of date now — every read again, which its orange line runs when an `lstat` fingerprint of the files, the index and HEAD has moved |
| `undodiscard` | **acts**: the sticky notice's **Undo Discard**; logs each receipt (kind, paths, record, Trash URLs) |
| `stashcontinue[:merge\|:rebase]` | **acts**: the error banner's **Stash and Continue**, waiting for the stash and the retry; with a mode, then answers the pull sheet if the retry opened one. Logs `stashcontinue: not offered` when the banner offers nothing |
| `alert` / `alertbutton:<title>` / `alertsnapshot:<name>` | log every text and button (with its key equivalent) of each alert sheet on screen and of the app-modal alert if one is up (`app-modal …`: the quit question with no window to ask on, a hidden window's ending), and for the app-modal alert how it is presented (`state: app active: … \| panel key: … \| default button cell: …`) — the snapshot draws an alert's buttons but not its text — and click one of its buttons, the app-modal alert's first; `alertsnapshot:` draws the app-modal alert's own window, text included, into `GITTER_DEBUG_SNAPSHOT_DIR/<name>.png`. A hidden window's ending alert also logs its buttons as built (`alert built: …`) |
| `update:check` / `update:look` / `update:wait` / `update:press:<download\|later\|skip\|page\|close>` / `update:state` | drive the update checker (needs `GITTER_DEBUG_UPDATE_FEED`). `update:check` is Check for Updates…, started or joined and not waited for; a newer release opens the Software Update window, and any other answer raises the app-modal alert that `alert` and `alertbutton:OK` reach. `update:look` is one automatic look, due or not (the toggle still counts), waited for, and then shows the held automatic result if it may show. `update:wait` waits up to 40 s until no check is in flight. `update:press:<b>` presses a window button (`close` is the close button) and logs the version showing after the press (`none` once the window closed). `update:state` logs the window, whether it is key, whether a check runs, the skipped version, the last check and the held automatic result. The scripted opener only logs `UPDATE would open <url>`; no browser starts. `panelsnapshot:<name>` draws the window and `menu:Gitter` lists the two menu items |
| `activate` | make Gitter the active app (`NSApp.activate()`), as a click on it would, and log whether it is and which window is key |
| `select:<path>` / `resolver` | select a working-copy file (a conflicted file's unstaged row, a resolved one's staged row) and wait for the resolver's read; `resolver` logs its state: kind, blocks or the whole-file reason, whether the file is what git wrote, the hash, the side names, the actions offered |
| `resolver:open[:<path>]` / `resolver:done` / `resolver:state` | focus mode on that file (or the first with conflicts), as **Resolve Conflicts…** opens it, waiting for its read and the sidebar's counts; Done; or nothing — each logs `focus: …`: the file, "Conflict N of M", what the centre shows, every sidebar row with its trailing text, the footer's line, the bars, whether Resolve File and Abort are on, and the window's number |
| `resolver:take:<ours\|theirs\|both\|bothTheirsFirst>` / `resolver:next` / `resolver:previous` / `resolver:undo` / `resolver:redo` | the current conflict's take, ⌘] and ⌘[, ⌘Z and ⇧⌘Z, as the keys do; each logs `focus: …`, and `draft: …` with the waiting count, the draft's flags and detachment, its chunks and its Result, and `columns: …` with the rows, whether every column is one paragraph per row, the caret, where TextKit has laid out the first line in view against its row's place (`layout:`), and the scroll offset (`resolver:state` logs those too) |
| `resolver:type:<text>` / `resolver:backspace` | types into the Result at the current conflict through the text view's own path (`insertText`, the caret rule, the store); `\n` is a line break. `resolver:backspace` is Backspace at the start of the line after the current conflict (`deleteBackward`): an edit across the conflict's edge, which merges the chunks it touches. Both log `the Result is read-only` / `refused` when the Result takes no typing. `resolver:type:` also logs how long the keystroke took: `resolver:type: took <a> ms to insert, <b> ms drawn, <c> ms by the next turn drawn` — `insertText` alone (the store and the columns' patch), that plus laying out and drawing the window, and until the next turn of the run loop is drawn too (what SwiftUI did with the change). One character a step, 300 ms apart, is how typing latency is measured in the real app (a Debug build at `-O`: `SWIFT_OPTIMIZATION_LEVEL=-O`) |
| `resolver:resolve` | Resolve File, waiting for its write |
| `resolver:showbase:on\|off` | the toolbar's Show Base |
| `take:ours\|theirs:<path>` / `keep:<path>` / `deletefile:<path>` / `markresolved:<path>` | **act**: Take Ours / Theirs, Keep … Version, Delete the File (`delete:` is the branch step), Mark Resolved — each through the resolver's own entry point, which logs the offer first, so a refused one shows |
| `confirmreplace` / `confirmmarkers` | answer the "changed since the conflict" sheet and the leftover-markers sheet |
| `reopen:<path>` / `confirmreopen` | open Reopen Conflict… for a resolved file (logs `reopen: not offered` when it is not), and answer it |
| `noticeshow` / `cancelsheet` | press the sticky notice's **Show Copy**; close the sheet on screen as its Cancel does — `quit` closes a sheet itself now, so this is only for a script that wants the sheet gone before it goes on |
| `bar` | log the operation bar: its sentence, Continue's and Skip's state and reason, the stop as read, the halted or stale list, the draft and the composer's note |
| `message:<text>` | replace the composer's draft (`\n` for a line break) |
| `continue` / `confirmempty` / `confirmothers` | **acts**: the bar's Continue, which runs or opens the sheet the stop needs; answer the empty-result sheet and the other-staged-files sheet |
| `skip` / `confirmskip` | open Skip This Commit…, and answer it for the commit it names |
| `confirmstageall` | answer Stage All's question |
| `commitdraft` / `usemessage` / `keepmessage` | commit the draft as it is (a merge's or squash's prefill); the composer note's "Use <sha>'s Message" and "Keep This Message" |
| `selectcommits:<rev,…>` | select those commits as a set, as ⌘-clicks would — each `HEAD` or a prefix of exactly one listed commit (`select:` is the resolver's file step); logs the set, in the order shown, and the detail pane's "N commits selected" line |
| `historymenu` | log the commit menu's history items for the selection, and each branch's "Rebase … onto …", with the reasons the disabled ones show |
| `pick` / `revert` / `rebaseonto:<rev>` | Cherry-Pick / Revert N Commits… on the selection, or Rebase … onto… a full ref name (`refs/heads/x`), `HEAD` or a listed commit: the plan, then the sheet (every line it draws) or the refusal |
| `confirmhistory` / `confirmrebase` | **act**: the history or rebase sheet's button, with the plan it shows |
| `newtag:<name>:<rev>[:<msg>]` | New Tag… on that commit, the field's live verdict logged, then Create Tag — annotated with a message (`\n` for a line break), lightweight without; `newtag::<rev>` only opens the sheet |
| `deletetag:<n>` / `confirmdeletetag` | open Delete Tag… for that tag (it opens after a config read, and the step waits for it), and **act**: its Delete Tag |
| `restoretag[:<n>]` | **acts**: the sticky notice's Restore Tag(s), or with a name that deleted tag's row's Restore Tag |
| `pushtag:<n>:<r>` / `deleteremotetag:<n>:<r>` / `confirmdeleteremotetag` | **act**: Push Tag to <r>; Delete from <r>…'s read, then its sheet (the id it is leased on, or "no such tag"), and its button |
| `prune:<remote>` / `confirmprune[:none\|:<ref>=<name>,…]` | Prune <remote>…: the listing on the lane, then the sheet — every ref with its id, the stranded count and commits, the holders, the default keep boxes with their names and verdicts, `<remote>/HEAD`'s target — or the notice; and **act**: its Prune with the default boxes, none, or those (each ref in full). A box, Keep All and Keep None are `tick:`, `press:` steps now |
| `cleanup` / `confirmcleanup[:<b,…>]` | Clean Up Gone Branches…: the rows (detail, ticked, where checked out, the unmerged warning) or the notice; and **act**: its button with the default ticks or those names |
| `pushbranch:<b>` / `confirmpublish:<remote>` / `ffbranch:<b>` | **act**: Push / Publish… / Re-publish of a branch from its menu, the publish sheet's button with that remote, and Fast-Forward |
| `upstream:<b>` / `setupstream:<b>:<ref>` / `unsetupstream:<b>` | Set / Change Upstream…'s sheet and its choices; **act**: the sheet's button with that full ref, and Unset Upstream |
| `adminmenu` | log every local branch's and remote's housekeeping items as their menus build them, with the reasons the disabled ones show, each remote's sidebar badge and tooltip ("no URL"), and the menu bar's Remotes menu |
| `prefill:<key>=<value>` / `prefill:clear` | what the next remote sheet's fields start with (`name`, `url`, `fetch`, `push`, `own` = 0\|1) — kept for old scripts, since `fill:` now types into a sheet; `bannerAnchor=bottom` starts a scrolling banner at its end |
| `addremote` / `confirmaddremote:<name>=<url>[=nofetch]` | Add Remote…'s sheet; and **act**: its button, fetching the new remote after unless `nofetch` |
| `editurl:<remote>` / `confirmediturl[:<key>=<value>\|…]` | Edit URL…: the read, then the sheet — each configured URL as shown, the fields' starting text, the "git connects to" line, the several-URLs notes; and **act**: its Save with the fields as `prefill` keys say |
| `renameremote:<remote>` / `confirmrenameremote:<new>` | Rename…'s sheet; and **act**: its button |
| `removeremote:<remote>` / `confirmremoveremote[:<keep>]` | Remove…: the impact's read, then the sheet — every ref with its id, the stranded count, the keep defaults, each sentence about upstreams, push redirects and refs left behind; and **act**: its button, `<keep>` as for `confirmprune` |
| `split` | log the window's width, the sidebar's width and whether it is collapsed, the commit list's and the detail's panes, the divider between them and its autosave name: `split: window w=… \| sidebar shown x=… \| commit list x=a..b … \| detail x=… \| divider x=… \| autosave …`, in `views` coordinates |
| `togglesidebar` / `resize:<w>x<h>` / `divider:<point>` / `sidebarwidth:<x>` | hide or show the sidebar as its toolbar button does (which a click cannot reach once a narrow window puts it in the toolbar's overflow menu), resize the target's window as `GITTER_DEBUG_WINDOW` resizes the first one, or move the browser divider to x in History and y in Working Copy, or the sidebar's edge to x, as a drag does (`setPosition`, which the splits' minimums constrain); each then logs the `split` line |
| `filter:<text>` / `sidebar` | set the sidebar filter's text as typing would (`filter:` empties it), and log every section the sidebar draws after it — each remote group and whether it is expanded, "No matches", and the count VoiceOver hears. From N1 it also logs `sidebar folded sections: tags` (the saved folding, `(none)`, and `(shown open while filtering)` while filtering), `sidebar Recent: main, fix/b, …` or `(hidden)`, `sidebar folders: feature(6, folded), fix(3, expanded)` and `sidebar plain: …` (both only while Branches is open), and `sidebar Stashes: <shown> shown, <hidden> hidden \| rows: stash@{0}, … \| toggle: Show All 8 Stashes` (hidden while filtering: the entries that do not match); a folded section's rows read `(folded, <its header count>)` — the snapshot cannot draw the sidebar, so this is how its structure is checked |
| `sidebarfold:<section>` / `sidebarunfold:<section>` / `sidebarfolder:<prefix>` / `sidebarstashes:all\|fewer` | a click on a section's disclosure (`recent`, `branches`, `worktrees`, `stashes`, `remotes`, `tags`) through the store's `setSection`, which saves the folding for this repository; a click on a branch folder's disclosure (a toggle, `setFolder`), or `sidebarfolder: no folder <prefix>` when the sidebar has no such folder now; the Stashes section's Show All / Show Fewer row. While filtering a fold or folder step logs `…: ignored, filtering` instead, as the store ignores the click. Each logs one line; follow it with `sidebar` |
| `worktrees` / `worktreemenu` / `pills` | log every worktree row (folder, branch line, marks and their tooltips, the changes read, this window's path and both titles — and the window number a window-scoped `screencapture -l` needs, since the snapshot cannot draw the sidebar); every worktree menu and every branch's held icon with Switch, Delete and Fast-Forward and their reasons; every "worktree:" pill |
| `openworktree:<folder>` | Open Worktree on that row, then the root and the titles. It is routed like any open: a window already showing that worktree comes to the front, otherwise this window switches. The launch guard refuses every step after it — another repository is open — and the app quits |
| `watchloads:<seconds>` | for that long, one line per finished snapshot load (HEAD, files, stashes, every branch's tip) — how a terminal's change in a linked worktree is checked against git |
| `reloadtiming` | a snapshot load, timed: when it landed, whether the worktree state was then still the one before, and when the worktree state's own read landed. Every step waits for a worktree read in flight before it runs |
| `comparewith:<full ref>` / `compare:<a>:<b>` | "Compare with "<current>"" on that branch, or a comparison of two full refs; then `comparestate`: the bar and its buttons, the moved line, the changes row, each group with its count and listed ids, the header, the selection, the files |
| `comparesheet` / `comparefilter:<text>` / `confirmcompare:<a>:<b>` | Compare Branches…'s presets and options, the options a filter leaves, and its Compare with those refs |
| `compareselect:<id\|changes>` / `comparepath:<path>` / `compareswap` / `comparerefresh` / `comparedone` / `comparemenu` / `comparecopy:<id>` | click a commit or the changes row, a file of the changes; Swap, Refresh, Done; log every branch's compare items with their reasons; Copy Commit ID onto a private pasteboard, read back |
| `sidebarclick:<branch>` / `reload` | a sidebar branch row's click (which ends compare mode); a snapshot load, as the watcher would start one |
| `loadolder` / `reveal:<branch\|tag\|id>` | one page more of History (what the end row scrolling in does), waited and timed; a sidebar click on that commit, waited until the table has scrolled to it or a notice ended the reveal, with whether it was selected at once and the times. Both log the history line, `depth=<n> complete=<bool>` with the end row's state, which `comparestate` logs too with no comparison |
| `search:<message\|file\|code>:<query>` / `searchselect:<n>` / `searchshow` / `searchstop` / `searchagain` / `searchleave` / `searchstate` | commit search (F1): open it, set the mode and the query and wait for the rows (the query may hold colons); select the n-th result (0-based) and log the detail's header id; Show in History on the selection; Stop; Search Again; Close Search; log the state. Most end with `search: mode <m> \| query "<q>" \| status <s> \| rows <n> \| cut <b> \| stale <b> \| first <up to 5 short ids> \| selection <sha\|nil>`; with search closed (after `searchleave` or `searchshow`) that line is `search: closed \| selection <sha\|nil>`. `searchselect` first logs `searchselect: detail <sha\|nil>` (`search: searchselect <n>: no such result` and no state line when there is no such result), `searchshow` with no commit selected logs only `search: searchshow: no commit selected`; `search` also logs `search timing: <n> ms` (the `searchDebounce` wait included); `searchstop` with no search running first logs `search: searchstop: nothing running`; a blocked window logs `search: blocked: <reason>` |
| `addworktree[:<b>]` / `folderproblem:<path>` / `confirmaddworktree:existing:<b>:<path>` (or `new:<name>:<start>:<path>`, `tracking:<name>:<remote ref>:<path>`) | Add Worktree… and what it offers; the folder field's live check for that text; and **acts**: its Add with that choice — the sheet's own controls are `press:`, `tick:`, `fill:` and `choose:` — then the notice or banner and the worktree list |
| `removeworktree:<folder>` / `removeworktreestart:<folder>` / `removeallmissing` / `worktreesheet` / `confirmremoveworktree[:none\|:<name>]` | Remove Worktree… (after the check, or at once so the progress state can be shot), Remove All Missing…, the sheet's every line; and **acts**: its button with the keep boxes as they start, none, or the one kept as `<name>` |
| `noticeopen` | the sticky notice's **Open** after an add (routed like Open Worktree); the launch guard then refuses the rest, and the app quits |
| `tags` | log every tag row as the sidebar draws it (icon, tooltip, VoiceOver), its menu with the reasons, the deleted tags' rows, and each commit's pills beside `%D` — the snapshot cannot draw the sidebar |

A step that starts network work waits for the lane to free as well, for up to 120 seconds, and a wait that runs out logs `BRANCH_ACTION wait timed out after <s>s: <what>`; a
step taken while the lane is already busy waits only for the mutation slot, so a second
network action is refused and logged at once. After each step a second line reports the lane
(its kind, remote and progress line), whether the banner offers Force Push and Stash and
Continue (with the stash's message, `-u` and the reason it is off), the three blocked reasons, the push button's title, the
tracking, the counts the Push and Pull buttons draw (`pushCount`, `pullCount`), the Push
tooltip, the remembered pull mode, how many snapshot loads have run, whether "Fetch
Automatically" is on and the last automatic fetch's failure. An automatic fetch on the lane
does not count as busy for this: the user's actions stop it and go ahead. Nor does a step wait it
out: the default wait is for no blocking network activity and no write running, so `idle` and a
`snapshot:` taken during an automatic fetch return at once (they used to wait for it to end).
`start:snapshot:<name>` still shoots a running push or fetch. `quit` and a refused launch or step
use the same `QuitFlow`. It waits for local writes on the regular run loop. When Quit proceeds, it
closes ordinary sheets and waits until AppKit shows none (0.27–0.29 s measured with branch and
remote-delete sheets), then asks AppKit to terminate. A failure or warning from a captured remote
write can call off Quit during that handoff. The repository window or a Quit alert shows the full
result. `QuitGuard` handles drafts and any remaining remote activity after the handoff. A click on the toolbar's Stop that the double-click guard drops logs
`stop click ignored`.

A slow transport, for cancelling and for working during a fetch, is configuration in the
scratch repository and not a hook: point `remote.<name>.uploadpack` (fetch) or
`remote.<name>.receivepack` (push) at a script that sleeps and then `exec`s
`git-upload-pack "$@"` / `git-receive-pack "$@"` — the same fixture GitCore's cancellation
tests use. Only ever against local bare repositories.

The clicks and keys in `GITTER_DEBUG_CLICK`/`KEYS`/`TYPE` run **once, after the last
step**, so a `wait:` step is what puts a click on a sheet that has gone out of date.

After every step one line goes to stderr, which is what a shell asserts on. `head` and
`selection` ride along because neither can be read out of git, and "the selection returns to
the working copy" is part of what these actions promise:

```
BRANCH_ACTION result: <sheet or nil> | notice: <…> | error: <…> | head: <…> | selection: <…>
```

The click and key variables wait for the window to actually become key first, and activate
the app, because an inactive window draws its selection in the unemphasized grey whatever
has focus. Start the binary itself, from `bash`, so that it inherits exactly the script's
environment — `open -a` passes only the `--env` variables it is given, none of a script's network
guards — with the fixture named, inside the script's own scratch directory:

```sh
unset SSH_AUTH_SOCK
GIT_ALLOW_PROTOCOL=file GIT_SSH_COMMAND=/usr/bin/false GIT_CONFIG_GLOBAL=/dev/null \
  GIT_CONFIG_NOSYSTEM=1 GITTER_DEBUG_OPEN="${fixture:?}" GITTER_DEBUG_CLICK=684,170 \
  GITTER_DEBUG_DUMP_RESPONDER=1 GITTER_LOG_DIR="${scratch:?}/logs" \
  .build/DerivedData/Build/Products/Debug/Gitter.app/Contents/MacOS/Gitter 2> harness.log
```

**Hosted Review fixture.** In the scratch repository named by `GITTER_DEBUG_OPEN`, configure
a fetch remote URL of `https://gitlab.review.invalid/platform/router.git`. Run
`GITTER_DEBUG_BRANCH_ACTION=hostedFixture` to open **!2461 Harden route policy** with Maya
Chen's account. Use the same defaults and log isolation as for any guarded launch.
`DebugHostedReviewFixture` injects the provider and keeps draft records under a unique
`.gitter-hosted-preview-…` directory in that scratch repository. The client
serves all reads and records mutations in memory without reaching the provider or Keychain.
It starts with 150 files, repeated filenames in nested folders, a rename, an omitted patch,
four drafts and multiple inline discussions. Two threads share new line 78 of
`services/review/rules/policy.swift`.

Use the real window's pointer and keyboard to open files and follow threads. Start at
`GITTER_DEBUG_WINDOW=800x640` or `1200x760` and resize across the center area's 720-point
threshold. Set the following variables before starting the guarded binary in the same shell.
The first 30-second pause is for opening and canceling a confirmation. During the second,
open the confirmation again and post the fixture review.

```sh
mkdir -p "${scratch:?}/snapshots"
export GITTER_DEBUG_SNAPSHOT_DIR="$scratch/snapshots"
export GITTER_DEBUG_BRANCH_ACTION='hostedFixture;wait:30;hostedFixture:ledger;snapshot:after-cancel;wait:30;hostedFixture:ledger;snapshot:after-post'
```

Both ledger readings go to the launch's stderr. The window snapshots go to the specified
directory. For scripted pointer and key events, put the post-interaction ledger and snapshot
steps in `GITTER_DEBUG_THEN`. Each new fixture launch starts with an empty ledger.

`hostedFixture:advance` changes the fixture's head and asks the active session to refresh.
Finish any write, settle the summary and close any editor or confirmation first. If the session
was busy when the head advanced, use **Refresh Hosted Review** after it becomes available
to see the stale drafts and move one to a line in the current revision.

## Status / roadmap

Stages files, hunks and lines; commits, amends and commits all tracked changes; creates,
switches, merges, renames and deletes branches, checks out remote branches and tags, and
aborts an operation or undoes a pending squash; fetches, pulls (merge or rebase) and pushes
the current branch, publishes and re-publishes it, force-pushes behind a lease and a
confirmation, deletes a branch on a remote, and keeps ahead/behind current with a quiet
automatic fetch.

Stashes all changes or selected files, with optional untracked files. Applies stashed changes
while keeping the entry. Records tracked files, hunks and lines before discarding them, moves
untracked files to the Trash, and offers Undo Discard when it can restore the changes. Offers
Stash and Continue when a switch, merge or pull is refused over local changes. Keeps a pushed
branch's pull-request link on screen until it is used.

Resolves conflicts in the app (milestone A2) — by whole file, or in your editor and then Mark
Resolved, with Reopen Conflict… while the operation lasts — and continues a stopped rebase,
cherry-pick or revert with the stopped commit's message, skips a commit with its changes
recorded first, and commits a merge or squash with git's prepared message.

Resolves conflicts in Resolve Conflicts, a focus mode that takes the window: Ours, an editable
Result and Theirs in three columns aligned row for row, with word-level marks; takes by button or
key, typing in place, undo and redo across both, Show Base, and Resolve File, byte-exact for
pure takes and keeping line endings; binary files, deletions and symlinks as whole files; and
every change kept until Gitter asks, before its own actions, a window's close or a quit, would
drop it, and kept read-only with Copy Result when the file changes outside Gitter. Files over
5,200 lines or 370 KB open with a read-only Result; takes still work.

Says when a newer release is out: a daily HTTPS check of the repository's latest GitHub release,
on by default and switched off under the Gitter menu, with Check for Updates… to ask at any time
and a window that links to the download.

Cherry-picks and reverts one or several selected commits as one git sequence and rebases the
current branch onto a commit or a branch (milestone B1), each behind a sheet the run checks
again; creates, deletes (with Restore Tag), pushes and remotely deletes tags, one at a time.

Keeps the remotes tidy (milestone B2): prunes a remote behind a sheet that names every ref with
its id and keeps a branch at the commits only they hold, cleans up branches whose upstream is
gone, pushes and fast-forwards a branch that is not checked out, sets, changes and unsets an
upstream, and adds, renames, re-points and removes remotes — a half-done rename or removal read
back and worded with how to finish.

Finds its way around (milestone B3): filters the sidebar's branches and tags as you type,
compares two branches — the commits only on each side and the changes one brings, from ids read
once — and lists, opens, adds and removes worktrees, a removal only behind Gitter's own check of
what git would delete, made again before git runs.

Shows the whole history (milestone H1): older commits load 500 at a time as you scroll, to the
first commit and a "Start of history" row, every refresh keeps the depth, and a sidebar click on
an old branch or tag loads down to it, selects it and scrolls to it — up to 50,000 commits back.
Reading the log is faster at every depth: a refresh of the newest 500 on a 100,000-commit
repository went from 0.32 s to 0.26 s.

Its tests are green on their first run (milestone E1): the GitCore gate is capped and the tests
pass uncapped too, no test has a wall-clock upper bound that load can exceed, a test signals only
processes it started, and the app's tests never touch your real defaults. A Stop ends a helper
of git's that ignores SIGTERM even when git itself has already exited, and a git killed by a
signal is reported as killed, never as an exit code (the corners left are the "Own the
reap" gap).

Works in several windows and quits with a sheet up (milestone E2): File › New Window opens a
second, independent repository window, each with its own sheets, lane and automatic fetch;
every open is routed to a window and a repository is never open twice; the open windows come
back at the next launch; and ⌘Q, the Dock's Quit and a logout close every sheet and quit, asking
first when a write is running in any window. The debug harness drives the controls inside
sheets and a second window, and the app's own tests run its store flows on isolated real git.

Answers a logout honestly and keeps a closed window's work (milestone E3): the quit Apple Event's
reply waits for Gitter's decision, so a logout learns that Don't Quit called it off; a window
closed while it is still writing or changing hides until its work ends, comes back when its
repository is opened again, and says with an alert if the work ended with something to read. The
app's tests gained a test backend over real git that can hold, fail or replace any one call, and
both test targets share one support library; requests that would start a change are refused while
one runs, A2's largest files are split, and GitCore reads a spaced `GIT_CONFIG_COUNT` as git
does, sees an operation in a worktree whose main checkout's path holds a newline, and no longer
lets a symbolic ref hide the commits a delete would strand.

Can be installed on other Macs, and keeps a log you can carry back: one script,
`scripts/package.sh`, turns a clean tree into an arm64 DMG signed with a Developer ID and notarized, or
with your own self-signed certificate (so macOS's folder grants survive an update), stamped with the build number and the
commit that About Gitter shows, and checked before it is wrapped; and every git call and every
message Gitter showed goes to a rotating `~/Library/Logs/Gitter/gitter.log`, which Help › Show Logs
opens.
[`docs/INSTALL.md`](INSTALL.md) covers installing, updating, the log and building your own DMG.

Colours code in diffs and in Resolve Conflicts (milestone S1): Tree-sitter reads each file after the
diff or the columns are already on screen, for 18 languages, Swift to Kotlin, and puts the colour on
the code's characters only, in Xcode's Default light and dark values adjusted to keep text readable on
every tint and selection. Resolve Conflicts' Result recolours 150 ms after you stop typing. Files over
1,000,000 bytes or 20,000 lines, unknown languages, lines over 2,000 characters and lines that no
longer match the file they were read from stay plain. The packages are pinned exactly and fetched by one resolve step you run; every
build, test and `scripts/package.sh` after it uses them with no network, and the DMG grows from about
3.3 MB to about 6 MB. About Gitter credits Tree-sitter, and `Acknowledgements.txt` in the app's
Resources carries the licences.

Kept Resolve Conflicts changes keep a way back (milestone K1): while they exist and Resolve Conflicts
is closed with no operation left, a bar above the detail pane names the files and has **Resolve
Conflicts…**; the same item is in Repository ▸ Resolve (`RepositoryCommands.resolveConflictsIsOff`)
and in the operation bar while one lasts. `resolver:state` logs `kept: bar … | available: … | changed: …`.

Finds commits (milestone F1): Find Commits (⌥⌘F) opens a bar over the commit list with three modes,
and its results take over the History list the way a comparison does (`RepositoryStore+Search`,
`SearchListView`). Each search is one cancellable `log --exclude=refs/stash --all --topo-order
--no-show-signature --no-notes --encoding=UTF-8 --root` read (`CLIGitBackend+Search`), listing at
most 50,000 matches (`CommitSearchLimit.rows`, H1's cap) in History's order, and every read runs
with `GIT_NO_LAZY_FETCH=1`. Measured with git 2.54 in scratch repositories: `i18n.logOutputEncoding`
re-encodes what `log` prints and `log.showRoot=false` hides a root commit's changes from `-S`, hence
the two pins; in a partial clone a Code search fetched every missing blob it diffed from the
promisor, and with the variable it fails at once (`CommitSearchError.contentsNotDownloaded`, worded
in the bar). **Message, Author or ID** reads every commit with its full message (`%B`) and matches
in the app (`CommitSearchMatcher`; `--grep` and `--author` would combine by AND, `--author` sees the
mailmapped name where History shows `%an`, and `rev-parse` resolves a branch named like an id before
the commit), an id form being 4 to 40 hex characters. **File** is `--full-history
--diff-merges=separate --name-only --no-renames --no-follow -- ':(glob,icase)**/*q*'
':(glob,icase)**/*q*/**'` with `\ * ? [ ]` escaped, which `GIT_GLOB_PATHSPECS` and
`GIT_NOGLOB_PATHSPECS` leave alone; git folds ASCII case only. Default history simplification
follows only the parent a merge kept a path from, so a deleted side branch whose change a merge
dropped (`-s ours`, a conflict resolved to ours, a change undone before merging, a fix also
cherry-picked) lost its commits; `--full-history` lists them, and a merge, printed once per parent
it differs from, is kept only when it differs from every parent (Ruling P19). The matches are
ordered by a `rev-list --exclude=refs/stash --all --topo-order` read beside the log (`--full-history`'s own order matched History's in 400 random small histories, but that is not proved). A query with an
interior empty, `.` or `..` segment, or a NUL, finds nothing and git is not run. **Code** is
`--no-textconv --no-ext-diff --find-renames -i -S<q>` (literal, ASCII case folded because the runner
sets `LC_ALL=C`, a merge's own changes not searched, no `-n`). The commit the user picked in the
results is revealed when search is left; an empty field leaves History live under the bar; a reload
that moved anything the walk starts from — every ref but `refs/stash`
(`RefCollection.walkedRefs`), HEAD, another worktree's detached HEAD (`SearchedHistoryTips`) — since
the read began runs a Message or File search again and only marks a Code one out of date (Search
Again); a reload while a search still waits out its debounce changes nothing, and quitting stops a
running search. On a generated 100,000-commit repository with 10,000 merges (~40-word bodies, 50 MB
of output, Cyrillic words in a quarter of them) a Message, Author or ID search takes about 0.6 s in a
Release build of GitCore (git alone 0.55 s), a miss or a hit, a query with 1,742 matches or one cut
at 50,000. It took 3.0-4.7 s: building a `Commit` and a message `String` for every record, and a
`components`/`join` normalisation of each. Now `LogParser.scanWithMessages` reads fields as byte
ranges and builds a `Commit` only for a match (stopping one past the limit), and
`CommitSearchMatcher.Session` matches each field on its UTF-8 bytes through a fold-key table; a field
holding a scalar with a non-plain folding (combining mark, `ß`, the Kelvin sign, anything outside the
BMP) or invalid UTF-8 takes the old Unicode way, and a test compares the two over those scalars. A
File search on the same repository takes 1.4 s for one file's name (500 matches), 1.9 s for a folder
(22,000) and 2.8 s for `e` (every commit, cut at 50,000), Release; the log read alone went from 1.2 to
1.4, 1.7 and 2.1 s with `--full-history` and the per-parent name lists, and the `rev-list` beside it
takes 0.4 s.

Gets you to your branches quickly (milestone N1): a Recent section at the top of the sidebar lists
the current branch and the branches switched to last (the HEAD reflog's `checkout: moving from …
to …` lines, read beside each snapshot and never failing it, then the newest tips), five at most;
Branches groups local branches sharing a first path segment into folders that start folded; every
section folds from its header, which then shows a count (except Recent), and the folding, the open folders and the
open remote groups are kept per repository in one defaults value, written only by a click; Stashes
shows the newest five with Show All; and the filter also matches stashes and shows everything it
matches open. The `sidebar` harness step logs the layout, since the snapshot cannot draw the
sidebar.

Lets local Git writes finish before quitting (0.8.2). A single modeless panel follows the writes
and their refreshes across repository windows and retains early results while other work finishes.
Cancel Quit leaves the work running. A clean result defaults to Keep Open and requires an explicit
Quit Gitter before the existing quit checks continue. A result that needs attention calls off Quit
and offers Show Repository with the operation's confirmation or recovery action still available
there. While Quit is pending, stores refuse new writes. Already authorized work can finish,
including local integration from a pull that was fetching when the local wait began.

Keeps stash and discard records (0.8.3). **Apply and Keep Stash** checks freshly listed SHA
membership after write admission, then applies the captured object ID once. A reordering or
duplicate SHA cannot redirect the apply to different content. A missing entry before apply
refreshes the list and reports the stale selection. A successful apply reports whether a
fresh read still saw that SHA, saw it gone, or could not check. Matching recovery actions are
consumed, with any valid Trash-only undo still available. **Drop Stash** is disabled because
another Git process can change which entry a reflog position names. Git accepts a full object
ID for apply and requires a reflog position for drop. A tip check, including a check that sees
the same top SHA despite a changed reflog, cannot make an ordinal drop conditional.

A confirmed empty entry is retained and reported. The push check distinguishes saveable work
from a nested untracked repository alone, so a concurrent entry cannot count as that push's
safety copy, including after a failed or interrupted push. For ordinary pushes with saveable
changes, a concurrent nonempty entry at the shared tip can still be attributed to this push.
**Stash and Continue** retries only on the backend’s `.saved` result. Undo Discard keeps
the record and consumes a restored receipt. The line undo checks the worktree, index and HEAD
before applying its patch, then verifies the restored bytes. A staged-side undo preserves any
new staging, and Trash restore leaves colliding items in the Trash. A refusal or failure after
record confirmation retains that record. If the store acknowledgment fails, the discard stops
before changing the files and reports the attempted label and object ID. The refusal says the files stayed as they were only
when that condition is established. Undo checks current list membership when reporting whether
the record is still listed. A failed observation preserves the undo outcome and reports that
the list could not be checked.

The 0.8.7 preview redacts remote credentials where Git diagnostics become log entries or UI
text. Arguments are classified before redaction so a revision or path with an `@` can be kept.
`CommandLogTests` checks the redacted fields and runs a remote configuration command to check
that Git still receives the original value.

The preview remembers **Hide from Gitter** and **Show Again** in app-local defaults, keyed by
the canonical Git common directory and full stash object ID. Linked worktrees share the same
visibility state. The sidebar filters the visible entries, and recovery resolves the original
object against the complete Git list. **Show Copy** can temporarily reveal a hidden entry in one
window. The stash visibility tests exercise reindexing, duplicate objects, independent clones,
restart and recovery.

Hosted Review in the preview adds explicit replies and supported resolution changes for GitHub
and GitLab. The provider clients derive typed targets from verified GitHub comment roots and
thread metadata or validated GitLab discussions. The session serializes writes through
`HostedReviewWriteGate` and rereads the request before dispatch. It persists the write
checkpoint and any submitted reply text before sending. An uncertain result requires a fresh
matching read and explicit acknowledgment before another write. Reply recovery copies are stored
separately from review drafts. The provider, session and hosted view tests cover action
eligibility, refusal, uncertain outcomes across restart and confirmed results after a failed
refresh.

The 0.8.8 preview keeps the resizable Hosted Review rail and request header outside the
adaptive center panes. `HostedReviewView` measures the space left by the rail. At 720
points or more it shows **Diff** and **Review** side by side. Below that it shows a pane
selector. Both panes keep their view identity through the layout change. The inactive
pane is hidden from hit testing and accessibility and its controls are disabled. The
compact layout follows the AppKit first responder or SwiftUI focus on collapse, then the
last explicit pane choice. An unsettled summary keeps Review visible and blocks compact
navigation to Diff. File rows open Diff on a click or Return on a highlighted file,
including on the selected file. Folder disclosure and refresh-driven selection leave the
pane choice alone.

`HostedReviewInlineFeedback` supplies file cues from the feedback placed on rendered diff
rows. It counts unique unresolved threads, threads with unknown resolution and saved drafts
separately. The row label supplies the path and counts for accessibility. Request-level
and unplaced or older feedback stay in Review. **Move to Current Diff…** opens Diff before
the user selects a new anchor.

The hosted diff remembers the first visible logical row and focused line action, including
on ordinary diff lines. The identity includes project, account, request, base/start/head
revision, and the raw old and new paths. Restoration requires a unique match for the old
and new coordinates. If the row disappears or becomes ambiguous, the diff scrolls back
to the file header. A missing focused action can fall back to the Diff heading or selector.
An omitted patch still uses its existing file-level fallback. The shared renderer only
registers these row focus targets when Hosted Review supplies them.

The request header shows confirmed write results and a **Review Recovery** shortcut
when recovery is available. The shortcut brings the Review recovery section into view
and gives its heading focus. A failed follow-up read keeps the confirmed outcome visible.
If the write needs reconciliation, the recovery section offers inspection, acknowledgment
after a matching refresh, and any saved recovery copies. An initial read failure can still
show reconciliation and reply recovery without a snapshot. All writes still go through
the existing session checks and provider confirmation.

### Shipped in v1.0.0

- **History Journal** groups commits by day and keeps graph lanes continuous across date
  separators. Switching to Working Copy and back preserves the Journal’s scroll position.
- **Wide Diff** gives Working Copy a larger diff pane beside the staged and unstaged files
  and the commit composer. Working Copy and History retain separate divider positions.
  Opening Find keeps the lines already selected for partial staging in the same diff.

See the [v1.0.0 release notes](https://github.com/Constantine-24/gitter/releases/tag/v1.0.0).

### Shipped in v1.0.1

- **Browse-to-stage.** Tab and Space select changed diff lines, and VoiceOver exposes them as
  checkboxes. With Find Commits open, the Stage button keeps the full selected-line count even
  in a narrow window. Closing Find restores keyboard focus to History. The split-view delegate
  fix keeps arrow-key navigation from crashing.
- **Working Copy headers.** Wrapped Staged and Unstaged actions stay above their dividers,
  including when Staged is empty and Unstaged contains one file.

See the [v1.0.1 release notes](https://github.com/Constantine-24/gitter/releases/tag/v1.0.1).
