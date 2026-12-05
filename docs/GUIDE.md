# Gitter user guide

Everything Gitter does, and how it keeps your work safe. The short version is in the [README](../README.md); building, testing and the code's layout are in [DEVELOPMENT.md](DEVELOPMENT.md).

## What it can do

- Browse commit history with a lane graph (gitk-style), all the way to the first commit: older
  commits load as you scroll
- View diffs of a commit, or of the working copy, with wrapping long lines, and in syntax colours
  for 18 languages (see "Syntax colours" below)
- Browse and review GitHub pull requests and GitLab merge requests from the repository window
- Copy a hunk, a file diff, or all changed files, then preview and apply a Git patch from the clipboard
- Stage and unstage whole files, individual hunks, or a hand-picked set of lines
- Commit, amend the last commit, or commit every tracked change in one step
- Create, switch, rename and delete local branches; check out a remote branch as a local
  tracking branch; check out a commit or a tag (detached HEAD)
- Merge, choosing each time between fast-forward if possible, always a merge commit, and
  squash — the last choice is remembered
- **Resolve conflicts** in the app, in **Resolve Conflicts**, which fills the window: the
  conflicted files in a sidebar, and three columns side by side — ours, the **Result** and
  theirs — with what each side changed marked down to the word. Take a side for each conflict
  with a click or a key, or type straight into the Result; nothing is written until **Resolve
  File**. Whole-file choices for what git cannot draw conflicts for (binary files, symlinks, a
  mode change, deletions); Open in Editor and **Mark Resolved**; and **Reopen Conflict…** while
  the operation is still going (see "Conflicts" below)
- **Continue** a stopped rebase, cherry-pick or revert from the operation bar ("Rebasing feature
  onto 5e248b9: stopped at commit 1 of 3 …"), with the stopped commit's message in the composer
  to keep or edit, or **Skip This Commit…**; commit a merge or a squash with git's prepared
  message; or end any of them: abort a merge, cherry-pick, revert, rebase or `git am`, and undo
  a pending squash
- **Cherry-pick** or **revert** one or several selected commits (⌘-click, ⇧-click) as one git
  sequence, in the order git needs — the sheet lists them, and the ones left out or likely skipped
  as already applied; **rebase** the current branch onto a commit or a branch, with the commits it
  replays, the merges it flattens and a warning when some are already pushed (see "History actions
  and tags" below)
- **Tags**: create one, annotated or lightweight, on any commit; delete it behind a confirmation,
  with **Restore Tag** afterwards; push one tag to a remote, or delete one there, leased on the id
  the sheet showed; tag pills on the commit rows and a tooltip with the tagger, date and message
- Hooks and commit signing apply as configured, because every commit runs through
  your own `git`, not a reimplementation of it
- Fetch, Pull and Push from the toolbar (Repository menu: ⇧⌘F, ⇧⌘L, ⇧⌘P). The running one
  shows, once it has run for 0.4 s, a spinner, git's own progress line and a Stop button
  (⌘. works from the start); browsing is never
  blocked, and a fetch does not block staging or committing either. In a window narrower than
  1,280 points — the default window, 1,200, is one — the progress line is left out, so the
  running item keeps its Stop and spinner in the toolbar instead of going into the »
  overflow menu; git's words are then the spinner's tooltip (and what VoiceOver reads). The
  item changes only when you resize the window across that width, never when a fetch starts
  or ends. A window that jumps in size while something runs (the zoom button, tiling, a
  display change) from wider than the line needs to narrower than 1,280 can still leave the
  running item in » until it finishes
- Pull fast-forwards when it can and says so in a notice (`Fast-forwarded to
  "origin/main".`). When both sides have moved on, it shows the branch, upstream and commit
  counts and asks you to choose Merge or Rebase. The last choice Git accepted is remembered
- Publish a branch that has no upstream (`push -u`), choosing the remote when there is more
  than one (`origin` preselected); Re-publish one whose upstream was deleted on the server
- A hosting service's pull-request link after a push stays on screen, with **Open** and
  **Copy Link**, until you close it, push again or open another repository — the link whole,
  without any user name or token. So does every notice with a button (Apply and Keep Stash,
  Undo Discard) or one that holds the only way back, such as the `git reset --keep <sha>`
  after a cherry-pick, revert or rebase, the `git branch <name> <tip>` after a force delete or
  after leaving commits behind on a detached HEAD. A success with a warning in it, such as
  "Pushed, but the upstream could not be set", stays too and is drawn with an orange warning
  sign instead of the checkmark, as is a revert left staged. Such a notice never pushes any
  notice with a button or link (Apply and Keep Stash, Undo Discard, Restore Tag, or a pull-request
  link's Open and Copy Link) off the screen. With one of those up it fades instead, and the log
  keeps every notice. Other notices fade after four seconds
- When the server refuses a push because it has commits you don't, the banner offers
  **Pull** and **Force Push…**; the force push is leased on the exact sha it showed you
- Delete a branch on a remote from the sidebar ("Delete on "origin"…"), with a warning that
  says whether its commits are held anywhere else
- Ahead/behind badges on the branch button and the sidebar's branches: `↑2 ↓3`, "gone" when
  the upstream was deleted, and `↑1 · main` when the upstream is a local branch; the Pull and
  Push buttons carry the same counts
- **Copy URL** and **Copy Push URL** copy a remote address with recognized login information
  removed. A usable SSH login can stay
- **Prune** a remote (Remotes ▸ Prune "origin"…, or the remote's sidebar menu): the sheet lists
  every remote-tracking branch the server no longer has with its full id, the commits only they
  hold — counted once — and a ticked "Keep … as" branch for each ref that alone holds some (Keep
  All / Keep None); **Clean Up Gone Branches…** then deletes the local branches whose upstream is
  gone, the merged ones ticked, the others with the unmerged warning (see "Remotes housekeeping"
  below)
- **Push** or **Fast-Forward** a branch that is not checked out, from its sidebar menu — never
  forced, and a fast-forward only when the branch has nothing of its own and no worktree uses it;
  **Set Upstream…**, **Change Upstream…** and **Unset Upstream** on any local branch
- **Add Remote…**, **Edit URL…**, **Rename…** and **Remove…** on a remote's row. Edit URL shows
  the configured address with recognized login information removed and any `insteadOf` rewrite
  on its own line. The removal sheet lists every ref it deletes with its id, the commits it would
  strand (keepable), and the branches left with no upstream or pushing elsewhere. A remote with
  no URL is in the sidebar, marked "no URL", and nothing talks to it until it has one
- **Stash** every change or only the selected files, with a message and, if you ask, untracked
  files too (Repository ▸ Stash Changes…, ⌥⌘S, or **Stash…** in the working copy). The sidebar's
  **Stashes** section lists them. Selecting one shows its files and diff read-only, with untracked
  files under their own heading. The row's menu offers **Apply and Keep Stash** and explains why
  **Drop Stash** is disabled. Use **Hide from Gitter** to move it into **Hidden Stashes** on this
  Mac. Each stash shows its message in the row, the detail and notices.
  If you leave the message blank for a stash of all changes, Gitter uses Git's own name, such as
  `WIP on main: 2153ff9 root`
- **Discard** unstaged changes by file, hunk or line, a staged file back to the last commit, or
  an untracked file into the Trash — always behind a sheet that says what goes and where the
  copy is kept. The notice offers **Undo Discard** when it can check and restore the copy (see below)
- **Stash and Continue** offers to save your local changes before retrying a refused switch,
  merge or pull. It retries when the push reports a saved entry. The recovery notice
  offers **Apply and Keep Stash** (see below)
- Fetch quietly in the background: when a repository opens and every 10 minutes after,
  unless **Repository ▸ Fetch Automatically** is unticked (on by default). It never shows a
  banner — a failure is only a small mark on the Fetch button, with the reason in its
  tooltip — and it never stands in your way: Fetch, Pull and Push stay available while it
  runs, and using one stops it (yours starts once the stopped fetch's git has gone — at once
  for a transport that honours the stop, about 2 s for one that ignores it)
- **Recent branches** at the top of the sidebar: the branch you are on, then the ones you switched
  to last, five at most; local branches grouped into folders by their prefix (`feature/…`); every
  section folds from its header, remembered for each repository. Stashes shows the newest five
  visible entries with **Show All** (see "Navigation" below)
- **Filter** the sidebar (⌘F): branches, remote branches, tags and stashes narrowed as you type,
  every word matching, case and accents ignored (see "Navigation" below)
- **Compare two branches**: "Compare with "main"" on any branch, or Compare Branches… — the
  commits only on each side with exact counts, and the changes one side brings, exactly as `git
  diff A...B` shows them
- **Find commits** (⌥⌘F): by message, author or id, by the file a commit changed, or by code it
  added or removed — results listed in History's order (see "Finding commits" below)
- **Worktrees**: a sidebar section with each worktree's branch, changes, lock and missing folder;
  branches checked out elsewhere marked; **Open Worktree**, **Add Worktree…** and **Remove
  Worktree…** (behind Gitter's own check of what git would delete), **Remove All Missing…**
- Quit safely while Git is busy. Gitter shows the result of a local write before you decide
  whether to quit. Quit also asks what to do about a running push (see "Windows and quitting"
  below).

### History Journal and Wide Diff

Select a commit in **History Journal** to inspect its changed files and diff. Date separators
group the commits while the graph keeps branch lanes continuous across those separators.

![History Journal with date groups on the left and the selected commit’s files and diff on the right](screenshots/history-journal.png)

Select **Working Copy** for **Wide Diff**. The Journal keeps its scroll position above the
workspace, where staged and unstaged files and the commit composer sit beside the diff. Tab to
an added or removed line and press Space to select it, then choose **Stage N Lines**. Find
Commits (⌥⌘F) keeps your line selection and shows the count on the Stage button.

![Wide Diff under the compact Journal, with the file lists and commit composer beside the patch and a Stage 2 Lines button](screenshots/wide-diff.png)

Most of the remaining screenshots show earlier window layouts around the feature being
illustrated. The Resolve Conflicts screenshot shows the editor with its toolbar and sidebar cropped.

![The remote toolbar: Fetch, "Pull ↓2" and "Push ↑2", with "main ↑2 ↓2" on the branch button](screenshots/remotes.png)

![A stash selected in the sidebar, with its tracked and untracked files, read-only diff and recovery notice](screenshots/stash.png)

The screenshot shows the earlier recovery button. The notice now offers **Apply and Keep Stash**.

![Discarding two selected lines: the sheet names them and where their copy goes](screenshots/discard.png)

![Resolve Conflicts on a file during a merge: ours, the Result and theirs side by side, row for row; the first conflict taken from both sides, the second waiting with ← Ours, Both and Theirs →, the third typed by hand and labelled "Edited by you", and Resolve File waiting for the one left](screenshots/conflict.png)

![A rebase stopped at commit 1 of 3 with its conflict resolved: the operation bar with Skip This Commit…, Continue Rebase and Abort Rebase…, the stopped commit's message in the composer, and Reopen Conflict… above the resolved file's diff](screenshots/operation-bar.png)

![Three commits of a feature branch selected in the commit list and the sheet asking to cherry-pick them onto main, oldest first](screenshots/cherry-pick.png)

![Deleting a tag just pushed to origin: the sheet says Restore Tag puts the identical tag back and that a fetch from origin would bring it back; the tag pill on its commit row](screenshots/tags.png)

![Pruning "origin": three remote-tracking branches the server no longer has, each with its full id; the three commits only they hold; and two ticked boxes keeping a local branch at each ref that holds them, with Keep All and Keep None](screenshots/prune.png)

![Removing the remote "fork": its four remote-tracking branches with their ids, the one commit only they hold with a ticked box keeping a branch at it, and the branch that will be left with no upstream](screenshots/remove-remote.png)

### Review local changes

In Working Copy, choose **Review Changes** to see changed files in a folder tree.
Expand a folder such as `.agents` to see the changed files inside it, including
untracked files Git would add. Select a file to read its patch. When it has
both staged and unstaged edits, both appear in labeled sections in the same pane.

Review Changes is read-only. Choose **Done** to return to Working Copy and
continue staging or editing your commit draft. For changes already committed
on a branch, use **Compare Branches…**.

### Review a pull or merge request

1. Open **Review Connections** from the welcome window or **Gitter → Settings**.
   Choose **Add Connection…**, then choose a provider.
   - **GitHub.** On GitHub.com, create a fine-grained personal access token. Give it access to
     the target repository and set its **Pull requests** repository permission to **Read and write**.
   - **GitLab.** On GitLab.com or your self-managed instance, create a personal access token with
     the `api` scope. Use the account that can review the project. In Gitter, enter the site's
     HTTPS address, including any path prefix, such as `https://gitlab.example.com/gitlab`.
   Paste the token and choose **Connect**. Gitter verifies the account before saving the token in
   macOS Keychain. Use **Remove Connection** to remove that token from Gitter. Once an account
   is connected, Review Connections offers **Open Repository…** when no repository is open.
   If another repository is already open, choose **File → New Window** and use **Open Repository…**
   in the welcome window.
2. Open the local repository and choose **Repository → Hosted Review** or the toolbar button.
   Choose a project matched from its remotes and the account you want to use in the left sidebar.
   Select a request from **Open Requests**, or choose **Open Link…**, paste a link for the selected
   project and choose **Open**. For a request from a fork, select the target project. **Done** returns
   to the local selection and its commit draft.
3. Keep the project, account, requests and changed files in view in the resizable sidebar. At
   narrower widths, the area beside it starts in **Diff** and you can switch to **Review** with
   the buttons above it. Use the Left and Right Arrow keys when a pane button has keyboard focus.
   At wider widths, **Diff** and **Review** appear side by side. If you narrow the window, Gitter
   keeps the pane with keyboard focus visible, or uses your last pane choice if neither pane
   has focus. Finish or discard an unsaved **Review Summary** edit before switching to **Diff**.
4. Expand folders in **Changed Files**. Click a file or highlight it with the keyboard and
   press Return to open its diff. You can reopen **Diff** this way even for the same file.
   A file can show an exclamation bubble for unresolved discussions, a question bubble for
   discussions with unknown status, and a pencil for saved drafts. Each count covers feedback
   Gitter can place in that file's current diff. Hover over the file row for its full path and
   counts.
5. In **Diff**, use a line's comment button to write and save a draft. Click a line's feedback
   bubble to read its threads and replies or manage its saved drafts. In **Review**, **Request
   Discussions** includes earlier review summaries. Expand **Outside Current Diff** to see
   older inline feedback and feedback whose location Gitter cannot display in the current patch.
   On an open GitHub pull request or GitLab merge request, supported discussion cards in the
   current diff and **Outside Current Diff** offer **Reply**. Write the reply and choose
   **Post Reply** to send just that reply. Use **Resolve** on an unresolved thread or **Reopen**
   on a resolved one when the card offers the action. Availability depends on the discussion and
   provider. Use **Open in Browser** when a diff or action is unavailable in Gitter.
6. To submit your review, open **Review**, add a summary if needed, choose a verdict and select
   **Review and Post…**.
   GitHub requires a summary for **Comment** and **Request changes**. The confirmation
   shows the account, request, revision, verdict, summary and saved drafts. GitHub keeps Gitter's
   unsent drafts on this Mac. GitLab saves drafts on the server. When you post feedback, GitLab
   publishes every draft pending for your account on the merge request when it processes the review,
   including drafts added after Gitter's final check. An approval by itself sends only the verdict.
   Use **Open in Browser** to manage drafts that Gitter cannot preview and publish.

When you return to **Diff**, Gitter can restore the line you were reading and the line control
you had focused if they still match the same request, account, revision and file. If the exact
line is missing or ambiguous, the diff starts at the top. If the patch is unavailable,
the file header shows an explanation and **Open in Browser**.

Use **Rich Text** to see formatting as you edit an inline draft, a discussion reply or the
**Review Summary**.
The controls are **Inline Code**, **Code Block**, **Bold** and **Italic**. Use **Format** (the Aa icon) for
headings, bulleted and numbered lists, block quotes, and HTTP or HTTPS links. Start a prose line
with one to six hashes followed by a space to make a heading, for example `## Notes`.
A code block can include an optional language for highlighting on the provider. Choose
**Markdown** to edit the source.
Drafts with syntax Gitter cannot edit in Rich Text open in Markdown with their source intact.
Saved drafts, discussions and the confirmation display supported formatting and show selectable
Markdown when Gitter cannot render the source.

Use **Refresh Hosted Review** to check for a new revision. A saved inline draft whose line is no
longer available appears under **Outside Current Diff**. When offered, choose **Move to Current Diff…**
to bring **Diff** forward, then click the new line's comment button and save the draft again.
Use **Open in Browser** for drafts
that require GitLab's review controls. Available verdicts depend on the request, account and
provider. On older GitLab instances, you can publish
supported saved drafts with the **Review Summary** empty. Use **Open in Browser** to add a review
summary or request changes when GitLab does not offer those actions in Gitter.

GitLab can treat a line starting with a slash command as a Quick Action on the merge request.
Gitter blocks drafts, replies and summaries with lines that look like Quick Actions, even inside
a fenced code block. Copy the text you want to keep and use **Open in Browser** to finish in
GitLab.

If Gitter refuses to post a reply, the reply text stays in the editor. If Gitter asks you to
refresh, copy the text, close the reply sheet, then use **Refresh Hosted Review** and check the
discussion before starting a new reply. If another write's outcome is uncertain, follow the
inspection and acknowledgment steps below before starting the reply again. Write results
appear below the request details in both panes. A confirmation such as “Reply posted.”
remains visible if the follow-up refresh fails. For a GitLab draft, the result tells you whether
the save or deletion completed while the displayed draft list awaits a successful refresh.
If a submission needs attention, confirmed feedback and verdicts appear alongside the warning.

If GitLab reports that feedback posted and approval still needs attention, use **Retry Approval…**
when Gitter offers it. It asks for approval again on the reviewed revision. Otherwise, use **Open
in Browser** to finish the approval.

If Gitter shows **Write outcome unconfirmed.**, use **Review Recovery** to go to the
recovery controls. When the request itself could not load, the center area shows inspection
and reply recovery controls directly. Use **Refresh Hosted Review** and inspect the drafts and
discussions. After an uncertain **Resolve** or **Reopen**, Gitter shows the discussion ID and
which action was attempted. Check the request with **Open in Browser** to see what landed, then
choose **I Checked the Outcome**. Retry only if the provider still needs the action.

For an uncertain reply, Gitter keeps the submitted text under **Reply Copies for Recovery**.
Use **Copy Reply** to retrieve the text for that discussion. Any **Draft Copies for Recovery**
appear in their own section. Each reply copy stays available after acknowledgment until you
choose **Discard Copy…** for it.

### Copy and paste diffs

In a Working Copy, commit, stash, or branch comparison diff, use **Copy Diff**
in the file header or **Copy Hunk** in a hunk header. Gitter copies plain Git patch
text. You can share it or paste it into a different Gitter window.

For one patch across every changed file, choose **Repository → Copy All Changes**.
In Working Copy this includes the net staged and unstaged changes from `HEAD`
and any non-ignored untracked files. Before the first commit the baseline is
empty. In a commit, stash, or branch comparison it copies that view's full diff,
including any untracked files saved with a stash.
Working Copy export follows Git's handling of assume-unchanged and sparse-checkout
paths. It refuses paths using an external Git content filter, such as Git LFS,
when Git cannot confirm the file is unchanged without running its filter.
Gitter names unsupported paths and keeps the existing clipboard contents if export fails.

In the destination window, choose **Repository → Paste Diff…** (⌥⌘V). Review the
repository, branch, affected paths, and patch, then choose **Apply Patch**. The
changes are written to the working copy as unstaged changes. The patch can add,
modify, or delete regular text files. If the destination changes while the
sheet is open, paste again to get a fresh preview.

A modification or deletion needs a clean existing file. An addition needs a
vacant path. You can keep staged and unstaged changes in other files. Finish
any Git operation and resolve conflicts before pasting. Use a UTF-8 Git patch
with the standard `a/` and `b/` prefixes. Gitter refuses binary patches, renames,
copies, mode changes, symlinks, submodules, checkout conversions, and targets
whose permissions or filesystem metadata Git would discard.

### Syntax colours

Diffs, and the three columns of Resolve Conflicts, show code in colour: keywords, strings,
comments, numbers, types, functions and so on. Gitter reads the file with Tree-sitter on your Mac;
nothing is sent anywhere, and only the colour of the characters changes. The tints, word marks and
selection stay as they are.

- **Languages.** Swift, Python, JavaScript (including JSX), TypeScript and TSX, JSON, HTML, CSS,
  SCSS, Markdown, YAML, Shell, C, C++, Go, Rust, Ruby, Java and Kotlin. Gitter knows a file by its
  extension, by a few well-known names (`Gemfile`, `Rakefile`, `Podfile`, `Fastfile`, `.zshrc`,
  `.bashrc`, `.profile`, `.babelrc`, `.eslintrc` and a few more) and, for scripts with no extension,
  by the `#!` line.
- **A moment later.** The diff or the conflict appears first, plain, and the colours follow a moment
  after. In Resolve Conflicts the Result takes its colours again 150 ms after you stop typing.
- **Review Changes.** Gitter colours the text in each hunk using the context in the patch. A patch
  that exceeds the review’s colouring limits stays plain.
- **When a file stays plain.** In other diff views, a file over 1,000,000 bytes or 20,000 lines, a language not on the
  list, and any line that is not the line the colours were read from, which happens with Git LFS
  pointers and clean filters. A single line over 2,000 characters, such as a minified bundle's,
  stays plain too, while the rest of its file is coloured. Plain is always the answer when Gitter
  is not sure.
- **Not coloured.** Languages inside another one: the script and style in an HTML file, and the code
  inside Markdown fences. Markdown shows its block structure only.

## Updates

Gitter checks GitHub for a newer release once a day. The first look comes shortly after launch, and
a later look runs when a day has passed since the last one. Nothing is downloaded or installed by
itself.

When there is a newer release, the **Software Update** window opens beside your work without taking
the keyboard. It shows the new version, yours, and the release notes as plain text, with:

- **Download** (the default button): opens the release's DMG in your browser and closes the window.
  Install it as in [INSTALL.md](INSTALL.md#3-updating).
- **Later**: closes the window and remembers nothing. The next daily check offers it again.
- **Skip This Version**: remembers that version and stays quiet about it. A newer one is offered again.
- **Release page ↗**: opens the release's page in your browser and leaves the window open.

The window waits while Gitter is in the background, a sheet or alert is up, or a quit is under way,
and appears when you are back.

In the **Gitter** menu, after About Gitter:

- **Check for Updates…** asks now, whatever the daily timer says, and answers every time: the window
  for a newer release (a skipped one too), or an alert saying you are up to date, that no release is
  published yet, that GitHub is limiting requests from your network, that GitHub answered with an
  error, or that it could not be reached or read. It is dimmed while a check is running.
- **Check for Updates Automatically** is ticked from the start. Unticking it stops the daily check
  and drops one that is running; Check for Updates… still works.

## Safety

Staging and unstaging change only the index (`git apply --cached`, `git add`, `git reset`)
and committing writes only to the repository. Branch operations change the working tree,
since that is what a checkout is; remote operations change another machine; and stash and
discard take changes out of your files, which is their whole point. So the promise is
restated rather than dropped — in the design's words:

> **Gitter never discards uncommitted work or commits without a confirmation that names
> what will be lost** — and a discard also leaves a copy that can be brought back.

Switch, detach, track and merge run plain git with **no force flag anywhere in the code**
(`--force`, `-f`, `--discard-changes`, `-B`, `-C`, `--merge` on switch are forbidden, and
a test greps the sources for them on every run). When git refuses, nothing has changed,
and Gitter shows the files git named rather than a wall of stderr. The same test forbids,
for the network: a bare `--force-with-lease`, any refspec beginning with `+`, `--mirror`,
`--prune` (except in the prune sheet's listing, a `fetch --dry-run` that deletes nothing), `--all`
on push, `--tags` and `--follow-tags`, `--delete`/`-d` on push,
`--no-verify`, `--autostash`, `--update-refs` on rebase, and the `pull` subcommand itself
(Gitter fetches and then merges or rebases as two steps it controls). For the working copy
it allows `stash` only in five exact spellings — never with a pathspec, `--keep-index`,
`--staged`, `--all` or `-p`, and never `drop`, `pop`, `clear`, `create`, `branch`, `show` or
`apply --index` — `restore` only with `--no-recurse-submodules`, and forbids `clean`,
`checkout`, `hash-object` and `--unidiff-zero` everywhere; `read-tree`, `update-index` and
`write-tree` may appear in one file only, the one that builds a discard's record in a
temporary index. For conflicts it allows `merge-file` only with `--object-id` (without it git
writes over its first argument), `restore --ours|--theirs|--merge` and `rm -q` only on one
path at a time, and `--skip` only as exactly `rebase --skip`, `cherry-pick --skip` or `revert
--skip`; `--quit` stays forbidden. For worktrees it allows only `worktree list --porcelain -z`,
`worktree add -q --end-of-options <path> <branch>` and `worktree remove --end-of-options <path>` —
never `prune`, `move`, `repair`, `lock`, `unlock`, `-f`, `-b`, `-B`, `--orphan` or `--detach` — and
no 3-dot range ever reaches `diff-tree`. A list of paths for `add`, `restore` or `rm --cached` goes
in a pathspec file rather than one argument per path: past 4 096 arguments macOS's `Process` does
not fail, it crashes the app, so every call is also checked before git starts. (Stage All still
passes its paths as arguments, `add -- <paths>` in batches of at most 1 000; only the writes of a
selection use the pathspec file.)

Sixteen actions can lose something without being asked for by name, and each is behind a
confirmation that says what goes and what stays:

| action | how it is confirmed |
|---|---|
| Abort a merge, cherry-pick, revert, rebase or `git am` | a sheet with that operation's own kept/lost wording — a rebase abort also takes unstaged edits, `am --abort` rewinds the branch past the patches it committed, a cherry-pick or revert range's abort past the commits it already made (named) — and **the exact list of files** it is about to put back, read live |
| Undo a pending squash | the same sheet: everything staged goes, including work staged before the squash if the squash was started outside Gitter, which is why the file list is not optional |
| Force-delete an unmerged branch | `git branch -d` runs first and either deletes or refuses *without changing anything*; only its refusal opens a warning naming the unique-commit count and the tip sha, and "Delete Anyway" is refused unless the branch still points at exactly that tip |
| Leave a detached HEAD holding commits on no branch, tag or remote | a warning naming the count and the full sha, with "Create Branch Here…" as the safe answer; leaving anyway prints the command that brings the commits back |
| **Force push** — only ever offered from a push the server refused because it has commits you don't | Gitter fetches, then a sheet names the remote and branch, shows **both shas in full** — the remote tip that will be replaced and your local tip that will be pushed — and lists the commits that will leave the server's branch, with their authors. On "Force Push" it re-reads your branch and refuses if it has moved since the warning; the push then carries `--force-with-lease=<remote ref>:<the remote sha shown>` and sends `<the local sha shown>:<remote ref>`, so what the server loses and what it gets are exactly what the sheet showed. If the server's branch moved meanwhile, git itself refuses (`stale info`) and nothing on the server changes |
| **Delete a branch on a remote** (sidebar ▸ remote branch ▸ "Delete on "origin"…") | Gitter fetches that remote, then a sheet names the branch, the remote and its tip in full, and says whether its commits are **held by no branch, tag or other remote Gitter can see** (and how many). The deletion is leased on that tip (`--force-with-lease=refs/heads/<b>:<tip>` with `:refs/heads/<b>`), so a branch that moved, or is already gone, is refused by the server and nothing is deleted. The notice afterwards prints the `git push <remote> <tip>:refs/heads/<b>` that recreates it |
| **Discard** — a file's unstaged changes, its staged and unstaged changes, a hunk, some lines, an untracked file, or Discard All | a sheet names every file with what it loses (`+12 −3`, `2 lines` with the lines themselves, `untracked → Trash`) and says where the copy goes. On confirm Gitter reads everything again and refuses if anything changed since the sheet was shown; then it **records** the tracked changes in the Stashes list before it touches a file, and moves untracked ones to the Trash (see "Stash and discard" below) |
| **Skip a commit** of a stopped rebase, cherry-pick or revert | a sheet names the commit and every file that goes back to how HEAD has it, resolved or not; Gitter first files their current contents in the Stashes list as `Skipped by Gitter: <sha> <subject>`, and skips only when every change in the working copy belongs to that commit — git's own `rebase --skip` resets every tracked file, your unrelated edits included |
| **Leave a commit out of a rebase** — Continue when the resolution leaves the stopped commit with no changes | "Leave d183fcd out of the rebase?": git would drop it without a word. When other files are staged the sheet says the opposite happens — the commit is kept, holding only them, under its own title and author |
| **Replace a hand-edited conflicted file** — Resolve File, Take Ours or Theirs (for one file or several), Delete or Keep on a file edited since git wrote the conflict | the sheet says which file changed since git wrote the conflict; the edited file is filed as `Replaced by Gitter: <file>` before anything is written |
| **Prune a remote** | Gitter asks the server which of the remote's branches it no longer has (a dry run that deletes nothing), then a sheet lists each remote-tracking branch with **its full id**, the commits that would be on no branch, tag or other remote afterwards — **counted once for all of them** — and a ticked "Keep … as <name>" for each ref that alone holds some. On Prune it counts again and refuses if more would be stranded, creates the kept branches first, then deletes each ref **only while it still holds the id the sheet showed** (`update-ref -d` with that id); one that moved is left alone and named. The notice lists every deleted ref with its id — a remote-tracking ref has no reflog to find it by |
| **Clean Up Gone Branches** | a sheet lists the local branches whose upstream is gone, each "merged" or "N commits only here"; merged ones are ticked, an unmerged one carries the unmerged-branch warning when ticked, and a branch checked out in a worktree cannot be ticked. Each is deleted only at the tip the sheet showed, after a recount; the notice lists every tip with `git branch <name> <id>` |
| **Remove a remote** | a sheet lists every remote-tracking ref git will delete with its full id, the commits that would be stranded (keepable, as for a prune), the branches that will have no upstream and the ones whose push silently goes to another remote. On Remove it reads all of that again and refuses on any difference; the notice is the only record of the deleted refs, each with its id and the `git update-ref` that brings it back |
| **Remove a worktree** (and **Remove All Missing…**) | Gitter checks first, off the main thread, everything git's own `worktree remove` would delete without asking — ignored files and folders (listed, with the count), assume-unchanged and skip-worktree edits, a repository nested anywhere in it, untracked files hidden by `status.showUntrackedFiles=no`, an operation in progress, refs that live only in that worktree (`refs/worktree/…`, a bisect's) and the commits only they hold — and refuses on any of them, or on changes, a lock or an unreadable folder, with the reason in place of the button. A detached worktree's own commits are listed with a ticked "Keep … as" branch. On Remove it makes the whole check again and refuses if anything differs — every ignored entry, not just their number — creates the kept branches, then runs git with those settings forced back. "The branch <b> stays" is said, and a half-done removal is read back and worded |
| **Reopen a resolved conflict** | the sheet says what comes back — conflict markers; for a binary file ours' version, with no markers; for a mode conflict ours' mode — and the resolution is filed as `Reopened by Gitter: <file>` first |
| **Drop what you changed in Resolve Conflicts** — by Mark Resolved, a whole-file take, Delete or Keep, the file row's stage button or Space, a take for several files, Skip This Commit…, Abort, opening a worktree or another repository in the window, closing the window or quitting | "Discard your changes to "README.md"?" names the files; the Abort sheet names them too; closing a window or quitting says how many files ("You have changes in 2 conflicted files that aren't saved. Close anyway?"). Cancel keeps them, and so does an action that is then cancelled at a later sheet, refused or fails |

Four more confirmations stand before a commit rather than a loss: **Mark Resolved** when git
still finds conflict markers in the file, **Resolve File** when the Result still holds marker
lines you did not take from a side, **Continue** when files that are not part of the
stopped commit are staged (git commits everything staged into it, under that commit's title),
and **Stage All** during an operation when it would add files outside it — named from the very
list Stage All stages, untracked files included even when `status.showUntrackedFiles=no` hides
them from the file list, and nothing is staged if that list changed after you agreed. In the force push,
delete-on-remote, discard, conflict and continue sheets Cancel holds Return and the
destructive button has no shortcut. A force push's sha is
spelled out rather than left to git on purpose: a bare `--force-with-lease` leases against
the remote-tracking ref, which Gitter's own automatic fetch rewrites — measured, in the
situation where the explicit lease answers `stale info`, the bare one force-pushed and took
a colleague's newest commit off the branch.

The Pull sheet keeps the reviewed branch, upstream and commit counts on screen. Your choice
applies to the commits behind those counts. If Gitter sees a branch switch, a detached HEAD,
a different checkout in the same folder, or a change to the configured upstream, either tip or
the history behind the displayed counts, the sheet explains why and
disables Merge or Rebase until you close it. Cancel, Return and Escape close the sheet. Run
Pull again to review the current branch. If Gitter discovers a change after you click Merge
or Rebase, it stops before integrating and explains why in the repository banner. A failed
verification has its own message, and either refusal leaves your remembered choice alone.

Pull with **Rebase** rewrites your local commits. The sheet says how many commits it
rewrites, that it needs a clean working copy, and that it flattens merge commits among them.
With no remembered choice, the sheet preselects Merge. The old tip stays in `ORIG_HEAD`
and the reflog. A rebase that stops on a conflict lands in the operation bar, where you can
resolve and Continue, Skip the commit, or Abort to put everything back.

Amending is an additional action with its own confirmation: it rewrites HEAD and leaves
the commit it replaces reachable from no branch, tag or remote. What stands in for the sheet
is that nothing else asks for it — you tick the Amend toggle yourself and the commit button
then reads "Amend Commit" — plus a warning, "Amending rewrites history that has already been
pushed.", when the branch tracks an upstream and has nothing ahead of it, which is exactly
when the commit being rewritten has already been pushed. And the replaced commit is still in
the reflog, as `HEAD@{1}`.

Amending is unavailable while any of those operations is in progress, and that is not
belt-and-braces: git refuses `git commit --amend` during a merge and a cherry-pick and
**accepts** it during a revert, a rebase, a `git am` and a pending squash (measured on git
2.54). Each of those four rewrites the commit the operation was standing on, leaving it
reachable from no branch, tag or remote, with nothing on screen to say so — the same kind of
loss the table above confirms, and one nobody would have been asked about. So Gitter refuses
all six itself, before git runs, and the Amend toggle says which operation is in the way.

A network write that is stopped or fails is **never reported as "nothing changed"**: a
stopped push says the remote "may or may not have been updated" and fetches to find out.
A stopped or failed fetch leaves the repository intact (no `*.lock`, `git fsck` clean).

The staging claim is verified by tests that read **every byte of every worktree file** before
and after each staging operation and require them to be identical (`worktreeSnapshot` keeps
the file contents, not a digest, so a failure can print what changed); every branch refusal is
tested the same way, with the index, HEAD and every ref compared as well, and every remote
refusal also compares every ref of the bare "server" repository.

### What Gitter sends

The daily update check is an HTTPS GET to
`api.github.com`, once a day, that asks for the latest release of Gitter. Gitter itself sets exactly
four headers on it:

- `X-GitHub-Api-Version: 2022-11-28`
- `Accept: application/vnd.github+json`
- `User-Agent: Gitter/<version>`
- `Accept-Language: en`

macOS adds its standard connection headers (`Host`, `Accept-Encoding`, `Connection`). No cookies,
credentials, cache or keychain are used. GitHub sees your IP address, as any server does, and the version you
run in the `User-Agent`; your repositories, paths and settings are not sent. Untick **Gitter ›
Check for Updates Automatically** to stop it.

Hosted Review authenticates every HTTPS request to the selected provider with the token for that
account. Browsing sends the project and request identifiers to retrieve files and
discussions. Saving GitLab drafts and posting reviews send the comment text, revision and line
positions needed for the selected action. Thread actions send the discussion or thread identifier
and the reply text or requested resolution state. Git network commands use your own `git` and its credentials.

### Credentials for Git commands

Every fetch, pull and push is your own `git`, so your credential helper (the macOS Keychain
helper included), your ssh-agent, your
`~/.ssh/config` and macOS ssh's Keychain passphrases (`UseKeychain`) all apply as they do in
a terminal. git is run with `GIT_TERMINAL_PROMPT=0`, so when it would have had to ask for
something it fails at once, and Gitter says what to do **once, in a terminal**:

- HTTPS with no stored login — "<url> needs a login that git doesn't have. Run git fetch once
  in a terminal to sign in; Gitter will use it afterwards." Run `git fetch` in that
  repository, sign in when git asks, and the credential helper remembers it.
- A key the server refused, or one git could not unlock — "<url> refused the login git
  offered. Run git fetch in a terminal to sign in again."
- An unknown ssh host key — "The server's host key isn't trusted yet. Connect once from a
  terminal (git fetch) to check its fingerprint and accept it."

**A passphrase-protected ssh key.** When the environment sets neither `SSH_ASKPASS` nor
`SSH_ASKPASS_REQUIRE`, Gitter starts its network git with `SSH_ASKPASS_REQUIRE=force`. A Mac
has no askpass program, so ssh can never ask for a passphrase or a host key — it fails in
about 50 ms with the real cause, however Gitter was launched. Before this, a Gitter launched
**from a terminal** had ssh stopped by the terminal (SIGTTOU) as it went to ask, before any
prompt was shown: the automatic fetch then hung until its 2-minute timeout, and a manual one
until Stop. Now it fails like any other refused key: load the key into your agent (`ssh-add`)
or let macOS keep its passphrase (`UseKeychain`), and Gitter uses it from then on. Your own
`SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE`, `GIT_SSH_COMMAND` and `core.sshCommand` are never
touched; if you set `SSH_ASKPASS` without `SSH_ASKPASS_REQUIRE` and start Gitter from a
terminal, ssh's own rules apply and it can still be stopped there.

### What fetch and push deliberately do not do

- **No prune on fetch.** Gitter's fetch, manual or automatic, always passes `--no-prune`, even
  when `fetch.prune`, `remote.<name>.prune` or `fetch.pruneTags` is set: pruning can drop the
  last ref to a deleted branch's commits, so it has a confirmation of its own — **Prune
  "origin"…** (see "Remotes housekeeping"). Until you prune, a branch someone deleted on the
  server keeps its `origin/…` ref, and its local branch keeps counting against it; the **"gone"**
  badge appears after a prune — Gitter's or a terminal's — or after Gitter's own "Delete on …",
  which removes the one ref it deleted. A "gone" branch's Push button reads **Re-publish**.
- **No tags.** Every push passes `--no-follow-tags`, even when `push.followTags` is set,
  including a force push and a deletion — measured, git otherwise publishes annotated tags
  beside the one ref it was asked to push, even beside a delete.
- **One branch at a time** — the current one from the toolbar, another from its sidebar menu
  (**Push "b"**) — always by an explicit refspec (`refs/heads/<b>:<remote ref>`), to that
  branch's push remote (`branch.<b>.pushRemote` / `remote.pushDefault` are honoured).
  The force push is the one exception to the spelling, not to the rule: it sends the sha its
  sheet showed (`<sha>:<remote ref>`), so what lands is the commit you were shown even if the
  branch moved meanwhile — and if it did, Gitter refuses instead.
- **No submodules.** Every push passes `--no-recurse-submodules`: with `submodule.recurse` or
  `push.recurseSubmodules=on-demand` set, git otherwise pushes the submodule's branch to the
  submodule's own server too. (This also overrides `push.recurseSubmodules=check`.)
- **No autostash.** Pull's fast-forward and merge pass `--no-autostash`: with
  `merge.autoStash` set, git otherwise stashes an edit the pull would overwrite, reports
  success, and leaves the file with conflict markers. Gitter shows git's refusal instead.
- **No fetch into your own branches.** A fetch is only a read of the server while the remote's
  fetch refspecs write into `refs/remotes/`. One that writes anywhere else
  (`+refs/heads/*:refs/heads/*`, a `--mirror=fetch` remote) would move your local branches or
  tags on every fetch, so Gitter does not fetch that remote — it says so, with the `git
  config` line that fixes it — and fetches the others.

### Stash and discard: where your changes go

**Stash.** "All changes" is git's own `git stash push` (with `--include-untracked` when you
tick it). "Selected files" is not: a stash with a pathspec takes every staged file with it, so
Gitter builds the entry itself from exactly the files you picked, in a temporary index that
never touches yours, files it as an ordinary stash entry, and only then restores those files;
a selected untracked file goes into the entry first and then to the Trash. An empty untracked
folder can be removed by Git without a saved copy, as the sheet explains. If Gitter sees an
empty entry after a push, it says “Git listed an empty stash entry. No changes were confirmed
saved. Gitter left the entry in place.”

**Hide from Gitter** moves a stash out of the main list. Expand **Hidden Stashes** and use
**Show Again** in the row's menu or on its eye button to return it to the list. Both actions
affect every entry with the same full stash SHA, even if Git renumbers the entries. Gitter
remembers the choice on this Mac across launches and shares it among windows for linked
worktrees of the same repository. A separate clone has its own choices. If you hide the stash
selected in your window, that window goes back to Working Copy.

A hidden entry remains in Git's stash list. Its row in **Hidden Stashes** still offers
**Apply and Keep Stash** and **Copy SHA**. Recovery notices can still apply or undo the matching
entry. **Show Copy** on a recovery notice opens the original entry in the detail pane. When the
**Stashes** section is expanded, it also shows a temporary row there until you change the
selection.

**Apply and Keep Stash** restores by the full SHA of the entry you chose, even if another Git
process moves it to a different position. If a fresh list read finds the entry gone before
applying, Gitter refreshes the list and says “That stash is no longer in the list. Nothing was
applied.” After a clean apply, the notice says whether the entry was still listed, had gone,
or the list could not be checked. Conflicts, partial restores and refusals are reported as
such. Git applies without `--index`, so it does not reinstate the stash's staged layer and
some new files may come back staged. A successful apply clears the matching recovery action.
If that action was **Undo Discard** and some items can still be put back from the Trash, the
notice keeps those items available for undo.

**Drop Stash** is disabled. The menu explains “Drop is unavailable because another Git process
can change which stash would be removed.” Git drops a stash by its list position. A terminal
command or another linked worktree can change the shared list between Gitter checking the
position and Git removing the entry.

**Discard.** Tracked changes are **recorded first**: before any file is touched, Gitter files
a stash entry named `Discarded by Gitter: <files>` (or `Discarded by Gitter: 2 lines in
<file>`) holding exactly the discarded files as they were, both layers — so even a crash in
the middle leaves at worst an extra entry. Then git does the discarding: `git restore` puts the
unstaged side back to what is staged, or the staged side back to the last commit (index and
disk), and a hunk or line discard reverse-applies just those lines. **Untracked files and
folders go to the macOS Trash**, never deleted (a folder goes whole, ignored files in it too).
The sheet is a snapshot: on confirm everything it showed is read again, and if anything
changed — a file edited in your editor meanwhile — nothing is discarded. If the discard is
refused or fails after Gitter confirms the record, the banner names the copy. If Git may have
filed the record but Gitter cannot confirm it, the banner gives the requested label and object
ID. Gitter stops before changing the files. A
refusal known to leave the files intact says “The files stayed as they were.” If the write
fails after it starts, the banner says the named files may be partly restored.

**Undo Discard.** The notice after a discard stays until you close it, and its **Undo
Discard** puts things back:

- To restore a file's unstaged changes, Gitter applies the record.
- staged and unstaged changes: the same, then the staged part is staged again — unless a
  commit was made, or something about that file was staged, since; then the changes come back
  unstaged, and the notice says why;
- some lines: the same lines go back, but only onto the file exactly as the discard left it
  (its bytes, its staged version and HEAD) — anywhere else they could land in the wrong place;
- untracked items: each one comes back from the Trash; one whose name is taken again stays in
  the Trash, and nothing is overwritten.

Gitter keeps the `Discarded by Gitter` entry after **Undo Discard**. Once a tracked change is
restored, its Undo action is consumed. For a line discard Gitter checks the restored bytes
against the record. If they differ, Undo reports that it could not verify the match. If an undo reports whether
the record is still listed, it checks the current list, so a copy removed outside Gitter is
shown as gone. If that check fails, Undo reports what it restored and says the list could
not be checked. A listed record can also be applied from Stashes. A line discard's record holds the
whole file, so stage that file's other changes first. Finder's **Put Back** is also available
for items in the Trash.

Line and hunk discard are offered only where a patch can take exactly those lines: not for a
binary, renamed or non-UTF-8 file, a change that covers the whole file, or a file whose line
endings are not the ones a checkout writes (under `core.autocrlf`, git would rewrite every
line). There the hunk offers **Discard File…** instead. Gitter blocks stash creation and apply
during a merge, rebase, cherry-pick, revert, `git am` or pending squash, and while a file is
still conflicted. Git's own stash silently ends some of these operations. Discard works during
an operation, except for a conflicted file (resolve it instead) and the staged side of a file the
operation itself changed — its commit would lose that change; a whole-file discard's **Undo**
then waits until the operation has ended (its `stash apply` would disturb it), and the copy
stays in the Stashes list meanwhile. Nothing is discarded for an intent-to-add (`git add -N`),
submodule or nested-repository path, nor where a file and a folder swapped places; tracked
files cannot be discarded before the first commit, since the record needs one.

### Stash and Continue

When a switch, a checkout, a merge (a squash too) or a pull is refused because of your local
changes, the error banner offers **Stash and Continue**. It stashes every change — untracked
files too when git named one in the way — as `Gitter: before switching to b`, `Gitter: before
merging b` or `Gitter: before pulling`. When the push reports a saved entry, Gitter runs the same action
again from the start. It identifies the entry by reading Git’s shared stash tip.
If two worktrees stash changes at the same time, the entry it observes can belong to the other
worktree. Check the entry’s contents before applying it in that case.

A Pull retry needs no second fetch. For a confirmed Merge or Rebase, Gitter checks the same
checkout, branch, upstream and reviewed history before stashing and again before retrying the chosen action. If the
review is stale or Git cannot verify it, the banner asks you to run Pull again. If the stash
was already saved, it stays in the Stashes list and the notice still offers **Apply and Keep
Stash**.

An automatic fast-forward retry decides from the reload after stashing. If the branches have
diverged, it asks for a fresh Merge or Rebase confirmation. Just before a fast-forward
merges, Gitter checks that your branch has no commits of its own relative to the upstream.
If it finds divergence at that check, it stops and asks you to run Pull again.

Your changes wait in the stash until you choose to apply them. If the push fails, produces
an empty entry or leaves Gitter unable to confirm saved changes, the action stops and the
banner says why. In the empty or unconfirmed case, it adds “The action was not retried.”

### Conflicts: resolve, continue, skip

**Opening Resolve Conflicts.** Select a conflicted file — its row shows git's letters, `UU`,
`DU` and so on, with the kind in words as the tooltip — and a card takes the diff's place: the
file's name, what each side did, how many conflicts it has, and **Resolve Conflicts…**. That
button, Return or a double-click on the row opens Resolve Conflicts on the file. So does
**Resolve Conflicts…** in the operation bar, there while any file is conflicted or changes are kept, which opens it
on the first file with conflicts, else the first kept one. Selecting a file never takes over the window by itself:
arrowing through the list only shows the card.

**What it shows.** Resolve Conflicts fills the window:

- **The toolbar.** The operation's sentence ("Merging feature/metric-units into main"),
  **Show Base**, the previous and next buttons around "Conflict 2 of 3", **Abort Merge…** (or
  Abort Rebase…, Abort Cherry-Pick…, Abort Revert…, with the same sheet as the operation bar's)
  and **Done**. Conflicts left by applying a stash or by Undo Discard have no operation to
  abort: the sentence says where they came from, and there is no Abort.
- **The sidebar.** The conflicted files, each with an orange dot while it waits and a green one
  once resolved, and "2 left", "Whole file", "Read only" or "Resolved" beside it. A resolved file stays
  listed until Done, and the footer counts them: "1 of 3 files resolved".
- **Three columns** that scroll together, row for row: **Ours**, the **Result** and **Theirs**.
  Each has its own line numbers, and grey rows where it has fewer lines than the others.

Ours and Theirs are git's two versions, read-only. They are read from the three versions git
keeps in the index (`git merge-file`), never parsed out of the file, so a line of your code that
looks like a marker stays code. A line that a side changed has that side's colour, blue for Ours
and purple for Theirs, and the words that changed are marked more strongly. The sides are named:
in a merge the branch you are on and the one merged; in a rebase **upstream** is ours and **your
commit** theirs (git's own sides, the other way round from what the words suggest); in a
cherry-pick or revert the commit being applied or undone.

The Result is the whole file as git's merge puts it together. A line only one side changed has
that side's colour and a "From Ours" or "From Theirs" label. Each conflict shows where it stands:

- **waiting:** a dashed orange box reading "Choose a side, or type here", with **← Ours**,
  **Both** and **Theirs →**;
- **taken:** the lines you chose, with a green bar and a label: "Ours", "Theirs", "Ours +
  Theirs" or "Theirs + Ours";
- **edited:** anything you typed, labelled "Edited by you".

The conflict you are on is outlined in orange across all three columns.

**Taking a side.** Click the arrow on a conflict's first row, in the strip beside Ours (→) or
beside Theirs (←), click a choice in the waiting box, or use the keys:

| keys | what they do |
|---|---|
| ⌃⌘← | take Ours |
| ⌃⌘→ | take Theirs |
| ⌃⌘↓ | take both, ours first |
| ⌃⌥⌘↓ | take both, theirs first |
| ⌘] and ⌘[ | the next and the previous conflict; past a file's last conflict, ⌘] goes on to the next file with conflicts |
| ⌘Z and ⇧⌘Z | undo and redo, for choices and typing alike |
| Escape | Done; while you are typing in the Result, the first Escape leaves the text and the second is Done |

**Both** in the waiting box takes ours first; ⌥-click it, or right-click it, for theirs first.
The bar at the bottom shows the keys for Ours, Theirs, both with ours first, and the next and
previous conflict, and the Repository menu lists Resolve Conflicts…, the four takes and Next and Previous Conflict.
**Use Ours for the rest** and **Use Theirs for the rest**, above each side, take that side for
every conflict still waiting in the file; the ones you took or edited stay as they are. A
conflict can be taken again: the new choice replaces the old one, and ⌘Z brings the old one back,
with no question.

**Typing in the Result.** Click into the Result and edit it like any text: anywhere, not only in
the conflicts. Typing into a waiting box replaces it with what you type, and a change anywhere is
labelled "Edited by you". An edit that runs across the edge of a conflict joins the two parts it
touches into one edited part. A line you type gets the file's own line ending, CRLF or LF,
whichever most of its lines use.

**Show Base** puts each conflict's base — what it was before either side changed it — in a grey
strip above it, or "No base: both sides added this". It stays on or off until you change it.

**Resolve File.** Nothing is written while you choose or type. **Resolve File**, at the bottom
right, is on once no conflict in the file is waiting; until then the bar says how many are left
("2 conflicts left in this file"). It writes exactly what the Result shows, in the form git would
have — line endings, filters, the executable bit, a missing final newline — and stages it, then
moves on to the next file with conflicts. If the Result still holds conflict-marker lines that
you did not take from a side, it asks first, before anything is written.

**Done.** Once every file is resolved, the sidebar's footer says "All files resolved — press
Done, then Continue". **Done** (or Escape) takes you back to the repository: history, the file
list, the commit message and the operation bar with Continue (Commit, for a merge). A file still
in conflict shows the card again. With no operation, the footer says "All files resolved — press
Done".

**Whole files.** Where git draws no conflicts inside the file — a binary file, a symlink, a mode
change, a merge driver of yours, a file one side deleted — the Result column says why and offers
that kind's own choices as large buttons: **Take Ours** / **Take Theirs**, or for a deletion
**Delete the File** and **Keep Their Version** (we deleted it, they changed it) or **Keep Our
Version** (the other way round). Ours and Theirs show their side's text when it is text, and
otherwise what it is: "Binary file, 2 KB", "Symlink to …", "Deleted on this side". A side that
has no version is not offered (git would delete the file and say nothing). A submodule conflict
is shown and explained, not resolved here.

**Several files at once.** Select files in the sidebar with ⌘-click or ⇧-click, then choose
**Take Ours for 3 Files…** or **Take Theirs for 3 Files…** from their right-click menu or the
footer. A sheet lists the files, the ones that get a copy first (below), and any file skipped
because it has no such side, such as a deleted one.

**Large files.** A file too large to edit here quickly, or one that isn't UTF-8 text, opens with
a read-only Result and a line under its header saying so: "This file is too large to edit here"
or "This file isn't UTF-8 text". Taking sides, with the buttons and the keys, and Resolve File
still work; only typing is off.

**A conflict Gitter cannot read.** If reading a conflicted file's versions fails, the Result
column says so instead of spinning: "Gitter couldn't read this conflict: <git's words>. You can
still open the file in its editor, or mark it resolved as it is.", with **Open in Editor**,
**Mark Resolved** (its usual check and sheet; not for a file both sides deleted) and **Try
Again**, which reads it again. A read that works, or selecting another file, ends it.

**Your work is kept until you resolve it.** What you do in the Result stays in memory, not in the
file, until Resolve File. Switch to another file and back, or press Done and come back, and it is
as you left it, with its undo, for as long as the window is open. Gitter drops it only when the
file is resolved, when you choose **Discard Changes** or **Reload** in the Result's ⋯ menu or
Reload on its bar, when you abort, or when you answer yes to one of these questions:

- **"Discard your changes to "README.md"?"**, with Cancel and **Discard Changes**, when you
  choose Discard Changes in the Result's ⋯ menu, and before Gitter writes over a file whose
  Result you changed: Mark Resolved, a whole-file take, Delete or Keep, the file row's stage
  button or Space, Take Ours or Theirs for several files, Skip This Commit…, and opening a
  worktree or another repository in this window. Your changes go only if the write then happens:
  Cancel on a later sheet, or a write that is refused or fails, keeps them.
- **Reload…** in the ⋯ menu asks first too, with the bar's own sentence, when you changed the
  Result. The bar's Reload does not ask: its sentence already says your changes will be
  discarded.
- **The Abort sheet** names the files with changes ("Your changes to "README.md" in Resolve
  Conflicts are discarded too."), and they go only once the abort has worked.
- **Closing a window** with changes asks first: "You have changes in 2 conflicted files that
  aren't saved. Close anyway?", with Cancel and **Discard and Close**. So does the Close in the
  alert about a hidden window whose work has ended.
- **Quitting** asks once, counting the changes in every window, with Cancel and **Discard and
  Quit**, before the question about a push that is still running. Cancel keeps every window and
  every change. After Discard and Quit the changes go only when Gitter really quits: Don't Quit
  at the push question keeps them.

**When something changes outside Gitter.** If the file is resolved, or its operation ends, in a
terminal or another app, your Result stays, read-only, with a bar saying why and **Copy Result**,
until Done or Discard Changes; Done asks before dropping a Result you changed. If Resolve
Conflicts is closed when that happens, a bar above the file list and diff says your changes are kept
("Your changes to "README.md" in Resolve Conflicts are kept.", naming every kept file). Its
**Resolve Conflicts…** opens the first of them, and the sidebar lists each as Read only. The same item is in
**Repository ▸ Resolve** whenever a file is conflicted or changes are kept, and in the operation bar
while an operation lasts. Done drops every read-only Result you changed, after asking ("You have changes in 2 conflicted
files that aren't saved…" when there are several), and the bar goes once nothing you changed is kept. With a commit, stash or comparison
selected during an operation the bar shows too, since the operation bar is only above the working
copy; the bar's button opens the first kept file.
If the file or git's versions of it change while you have changes, a bar says "This file changed
outside Gitter. Reload it to see the new version; your changes will be discarded.", with
**Reload**, **Keep Editing** and Copy Result, and Resolve File refuses to write over the newer
file. If the operation ends outside Gitter while Resolve Conflicts is open, a notice says so ("The
merge ended outside Gitter.") and Resolve Conflicts closes, unless it still holds a Result you
changed, which stays on screen read-only as above.

**Your own editor.** In the Result's ⋯ menu, **Open in Editor** opens the file; resolve it
there, then **Mark Resolved** stages it as it is on disk — and asks first when git still finds
conflict markers in it, as do the file row's stage button and Space. A file you edited since git
wrote the conflict opens in Resolve Conflicts from git's conflict, not your edited file, with a
bar: "This file was edited after the conflict; resolving here replaces those edits. A copy will
be kept." Resolve File, a take, Delete or Keep then asks first and files the edited file in the
Stashes list. Every write checks that the file and its index entries are still what was on
screen; if not, nothing is written and the banner says so.

**Reopen Conflict…** (in a resolved file's staged-row menu, and above its diff) brings the
conflict back while the operation is still in progress: the markers again — or, as the sheet
says, ours' version of a binary file, ours' mode for a mode conflict — with the resolution filed
first. It is not offered once the operation has ended, for a file resolved by deleting it, or
for a symlink.

**Continue and Skip.** The operation bar says where the operation stopped and what comes next;
**Continue** is off until every file is resolved, with the reason as its tooltip and on a line
under the sentence. The composer holds the stopped commit's message without git's comment
lines: leave it and git's own message goes through unchanged, with the original author and date
(a revert is yours); edit it and yours is used. A message edited for another commit, or typed
before the operation stopped, is flagged first: use the stopped commit's message, or keep
yours. Continue asks first when other files are staged (git would put them into this commit)
and, in a rebase, when the resolution leaves the commit with no changes (git would leave it
out). A cherry-pick or revert of several commits stays blocked while a tracked file has
unstaged changes, because git would make this commit and then stop the range half-way.
**Skip This Commit…** is offered only when every change belongs to the stopped commit, and
files those changes first. A merge or squash ends with **Commit**, prefilled with git's message.
**Abort…** asks as before, and when a cherry-pick or revert of several commits has already
made some of them (you continued past a stop, then it stopped again), the sheet names those
commits: git's `--abort` takes the branch back to where the range began, so they leave the
branch and stay only in git's reflog for a while.

**Where the copies go.** Each is an ordinary entry in the Stashes list:

| entry | made by | holds |
|---|---|---|
| `Replaced by Gitter: <file>` | Resolve File, a take (for one file or several), Delete or Keep over a file edited since the conflict | the edited file |
| `Reopened by Gitter: <file>` | Reopen Conflict… | the resolution, staged and on disk |
| `Skipped by Gitter: <sha> <subject>` | Skip This Commit… | the skipped commit's files as they were, half-resolved ones included |
| `Discarded by Gitter: …` | a discard during the operation | as in "Stash and discard" above |

The notice after each offers **Show Copy**, which selects the entry. Apply becomes available
after the operation ends and all conflicts are resolved. When Skip finishes the operation, its
notice offers **Apply and Keep Stash** straight away.

### Finding commits

**Find Commits…** (⌥⌘F, in the Edit menu) opens a bar over the
commit list; type and the list shows the commits that match, in the order History shows them,
among every commit History shows (stashes are left out, as in History). The mode menu beside the
field chooses what is searched:

- **Message, Author or ID** (the default). What you type, as one phrase, must appear in the
  commit's message (subject or body) or in the author's name or email; any run of blanks or line
  breaks counts as one space, so a phrase wrapped across two lines of a body is found. Four to forty
  hex characters also match the start of a commit id (a branch named like an id does not get in the
  way). Case is ignored; accents are not.
- **File.** Commits that changed a path containing what you typed: a fragment of a name
  (`Sidebar`), a folder (`docs/`) or part of a path (`Views/Sidebar`). Every commit that changed it
  is listed, including those of a branch whose change a later merge did not keep (merged with
  `-s ours`, say, or undone before merging), which plain `git log -- <path>` leaves out. A merge is
  listed only when it changed that path compared with each of its parents. Only ASCII case is
  folded for File and for Code, so `É` does not match `é` there.
- **Code.** Commits that added or removed the text you typed in a file's contents (git's `-S`: the
  number of occurrences changed). It is literal, not a pattern, and a merge's own changes are not
  searched. It reads every change in the history, so a rare string in a large repository takes
  seconds.

The status line under the field says how many commits matched (or "No commits match"), and
"Searching…" with **Stop** while a search runs; Stop ends that search and clears its rows ("Search
stopped"). Typing waits a moment, then searches; a new query or a mode change replaces the one
running. At most 50,000 commits are listed, and the line says "Showing the newest 50,000 matches"
when a search found more. If a search fails, the bar shows git's whole message.

Searching only reads the repository. In a partial clone (one made with `--filter`) it never
downloads what the clone left out: a search that needs contents the clone lacks, usually a Code
search, says so instead of fetching them.

Select a result to see its files and diff as in History. Right-click one for History's menu, and a
single result also offers **Show in History**, which closes the search and scrolls History to that
commit, loading older commits if it must. **Esc**, the **Close Search** button, or ⌥⌘F with an
empty field leaves the search: a commit you picked among the results stays selected and is
revealed in History. With an empty field History stays usable under the bar.

If a fetch, a commit or a checkout moves anything History's list starts from (a branch, a tag,
HEAD, another worktree's HEAD, a note or any other ref) while a Message or File search is showing,
it runs again by itself and keeps its rows until the new ones arrive. A Code search is not
run again, because it can take seconds: it is marked out of date, with **Search Again**. Find
Commits is off while a sheet is open and in Resolve Conflicts' focus mode, and a comparison and
search end each other.

**What stays a terminal job.** `git am --continue` and `--skip` (Gitter only aborts an `am`), a
submodule conflict, reopening a file resolved by deleting it, unstaging a whole file while an
operation is in progress (the row's "−" and Unstage All stay off throughout: they can end the
operation or collapse a conflict; a modified text file can still be unstaged hunk by hunk or
line by line, an added file not as a whole), and `--quit`. When a cherry-pick or revert range stops part-way with no operation
left — git made or skipped one commit, then refused the next — a bar lists the commits git did
not apply and the commands, with full shas, that apply them (**Copy Command**), and warns that
`--continue` would leave the first one out. A cherry-pick started over such a leftover list is
not continued, skipped or aborted by Gitter at all — git's `--continue` would resume the old
list and its `--abort` rewind past it — and the bar gives the safe way out instead. A range
commit you concluded with `git commit` in a terminal shows as waiting, with the `git
cherry-pick --continue` that applies the rest.

### History actions and tags

**Cherry-pick and revert.** Select one or several commits in the list (⌘-click, ⇧-click — the
detail pane shows the first, under "3 commits selected. Showing the first.") and right-click:
**Cherry-Pick 3 Commits…** or **Revert 3 Commits…**. The sheet lists the commits in the order git
will get them — a cherry-pick oldest first by the graph, never by date (a skewed clock would get
that wrong), a revert newest first — and runs them as one git sequence. Commits the branch already
contains are left out and named; a commit whose change the branch already has as an identical
patch "may be skipped as already applied", and the notice afterwards names the ones git skipped.
A merge commit is refused with the reason (there is no mainline picker), and so is a revert of a
commit the branch does not contain. When git stops on a conflict, the operation bar of "Conflicts:
resolve, continue, skip" takes over. A revert's message is always git's own `Revert "<subject>"`
(or `Reapply "<subject>"` for a revert of a revert), whatever `revert.reference` says — for the
commits still to go after a stop too, when Gitter's Continue or Skip goes on (git does not keep
that choice in the sequence), and so also for a revert range started in a terminal and continued
in Gitter. The commit git stopped on keeps the message git wrote for it.

**Rebase onto a commit or a branch.** **Rebase "main" onto Here…** on a commit row, **Rebase
"main" onto "feature"…** on a branch or remote branch. The sheet lists the commits that will be
replayed, oldest first — or says that nothing is rewritten ("already contains", "moves straight
forward") — and how many merge commits are flattened into a line (always: `--no-rebase-merges`,
whatever `rebase.rebaseMerges` says), how many are skipped because the target already has them,
and, in orange, how many are already on a remote (pushing afterwards then needs a force push).
The target goes to git as a full commit id, so a tag named like the branch cannot redirect it.

**Before any of them runs.** All three are refused while an operation is in progress or any
tracked file has changes, staged or not (untracked files are fine): a sequence that starts clean
cannot halt half-way on a tracked change of yours. An untracked file that a later commit adds can
still halt it, and the halted bar then lists what is left. The banner offers **Stash and
Continue**. When the push reports a saved entry, the sheet comes back for you to confirm. The
sheet is a snapshot: if the branch moved, you switched to another branch (even at the same
commit), the target moved or the commits changed while it was open, nothing runs and the banner
says "The branch changed while this was open … Ask again to see what it would do now." A rebase
also refuses when more of its commits are already on a remote than the sheet said (its warning
was then too weak), with "What the rebase would do changed while this was open (the target, the
commits to replay, or how many are already pushed), so nothing was rebased. Ask again to see
what it would do now."; fewer than it said is no reason to refuse. Both banners have an **Ask
Again** button, which plans the action again and puts the sheet back up.

**The way back.** The notice after a cherry-pick or revert says the reflog keeps where the branch
was, with the command: `git reset --keep <full sha>`; after a rebase, that the old tip is
`ORIG_HEAD` for now (the next reset, merge or rebase overwrites it), with the same command. Both
stay until you close them (a rebase that only fast-forwards, or finds nothing to do, rewrites
nothing, and its notice fades). A single revert that git could not commit — a signing failure,
or a `prepare-commit-msg` hook saying no — leaves the revert staged with no operation git can
show; a notice says so in git's words, with the orange warning sign, and stays, and git's revert
message waits in the composer: Commit it, or Discard it.

**Tags.** **New Tag…** on a commit's menu: annotated, with a message stored exactly as typed (`#`
lines and blank lines kept), or lightweight; never signed, whatever `tag.gpgSign` says. The name is
checked as you type, and refused where git would later read it as something else: a branch's or a
remote's name (`main`, `origin`, `origin/x` — git takes the tag first in every command that names
it), git's own names (`HEAD`, `@`, `MERGE_HEAD`, `ORIG_HEAD` and the like, which would make a clean
repository look mid-merge, and `stash`, which Git uses for its stash ref), seven or
more hex digits (an abbreviated commit id), and an existing tag in any case (`V1` beside `v1`; the
file system cannot tell them apart). The sidebar's Tags rows show the kind by their icon and the
tagger, date and message as the tooltip, and the commit list's tag pills come from the tag list
itself, so `log.decorate` settings cannot hide or rename them.

**Delete Tag…** deletes only if the tag still holds what the sheet showed (one compare-and-delete;
otherwise nothing is deleted and the banner says so). The sheet says whether a fetch would bring
it back — a remote this session saw holding this very tag does, a remote set to fetch no tags
does not. Tags have no reflog, so Gitter keeps the way back itself: the notice offers **Restore
Tag** (one **Restore Tags** for several), and once the notice is gone each deleted tag stays as a
dimmed, struck-through row under Tags with Restore Tag in its menu — for as long as the repository
stays open. A restore brings back the identical tag, message, tagger and date included; the
terminal command, `git tag --no-sign <name> <id>`, is in the notice and the row's tooltip.

**Push Tag to "origin"** sends exactly that one tag (`--no-follow-tags`, so `push.followTags`
cannot add others); one already there says so, and when the remote has a different tag of that
name nothing is pushed: Gitter never replaces a tag on a remote. **Delete from "origin"…** reads
the remote's tag, shows its id and whether it is the tag you have here, and deletes it only while
the remote still holds that id (a lease; if it moved meanwhile, nothing is deleted). Your local tag
is kept, and when a tag here holds the same object the notice gives the `git push` command that
puts the remote one back. A plain git server's `receive.denyDeletes` protects branches only, not
tags — only a server hook or a hosting service's tag protection can stop this delete.

**What stays a terminal job.** Interactive rebase (reorder, squash, fixup, drop, reword);
cherry-pick `-x`, `--no-commit` and `-m` (a merge commit); signed tags; pushing all tags at once
(`--tags`); moving a tag (`tag -f`, or replacing one on a remote); and symbolic refs under
`refs/tags/`, which Gitter lists but neither deletes, pushes nor restores — git's own delete would
follow one to the branch it names, and a restore could not bring a symbolic ref back.

### Remotes housekeeping

**Prune "origin"…** — in the Remotes menu, and on the remote's row in the sidebar — asks the server
which of the remote's branches it no longer has. That listing is git's own dry run (`fetch --prune
--no-prune-tags --dry-run --porcelain`): it runs on the network lane like a fetch, with a Stop,
and deletes nothing. Only refs under `refs/remotes/` are listed, so a mirror-style remote is
refused, and `fetch.pruneTags` cannot add your local tags. The sheet shows each ref with its full
id, then the commits that would be on no branch, tag or other remote once they are gone — one
count for all of them, since two refs can share commits — and a "Keep "origin/x" as" box with a
name for each ref that alone holds some, ticked. **Keep All** and **Keep None** set every box, and
"Keeping 2 of 3." says where you are; a name that is taken or not a valid branch name says so as
you type. When `origin/HEAD` points at a ref being pruned the sheet says it will point at nothing
— a later fetch does not repair it. Prune then counts again (refusing if more would be stranded
than the sheet said), creates the kept branches, and deletes each ref only while it still holds
the id the sheet showed: a ref that moved meanwhile — a fetch updated it, say — is left alone and
named. The notice is the only record of what was deleted, so it lists every ref with its id and
the `git update-ref` that brings one back. Gitter's own fetch still never prunes.

**Clean Up Gone Branches…** (Remotes menu) lists the local branches whose upstream is gone — a
remote branch deleted on the server and pruned, or a deleted local upstream. Each row says
"merged" or how many commits exist only on it; merged rows start ticked, an unmerged row shows
the unmerged-branch warning when you tick it, and a branch checked out in any worktree cannot be
ticked. Each ticked branch is deleted only at the tip the sheet showed, after its commits are
counted again; the notice lists every tip with `git branch <name> <id>`. git deletes a branch
even when another process holds `.git/config`, and then leaves its `branch.<name>.*` settings
behind (measured); Gitter reads them back and gives the `git config --remove-section` that
removes them.

**Another branch.** A local branch's menu has **Push "b"** (or **Publish "b"…** when it has no
upstream) and **Fast-Forward "b"** for a branch that is not checked out. Push is the toolbar's
push for that branch — never forced; a refusal because the server has commits you don't says to
fast-forward it, or to check it out and pull. Fast-forward fetches first, then moves the branch to
its upstream's commit with one compare-and-set on the tip it read (`update-ref --no-deref` with
both ids), and only when the branch has no commits of its own and no worktree uses it — checked
out, being rebased or bisected, or a `rebase --update-refs` there would move it. The checked-out
branch keeps Pull. Merging into or rebasing a branch that is not checked out stays a terminal job.

**Upstream.** **Set Upstream…** / **Change Upstream…** picks any fetched remote branch or local
branch; git gets the full ref name, so a tag or branch of the same short name cannot redirect
it, and Gitter reads what git wrote back — overlapping fetch refspecs can make git record a
different branch, which is then shown as written. When `branch.autoSetupRebase` makes git add
`rebase = true`, the notice says so. **Unset Upstream** leaves the branch's `rebase` and
`pushRemote` settings as they were.

**Remotes.** **Add Remote…** checks the name as you type — git's rules, plus a leading `-`,
`HEAD`, `@`, and a remote of that name or nested in one, ignoring case — and refuses a URL that
begins with `-`, is an `ext::` command or holds a control character; it adds the remote without
fetching (never `remote add -f`) and then fetches it with Gitter's own fetch. **Edit URL…** edits
the configured address. When an `insteadOf` rule rewrites it, the “git connects to …” line shows
the address Git uses. If Gitter withholds the full configured address, the field starts empty.
Leave it blank to keep the configured address. The line beside the field shows the redacted
address or `[redacted address]` for an ambiguous address. Ambiguous addresses have no copy
action. Display and copy remove recognized login information and can keep a usable SSH login
such as `git@`. A URL's path, query and fragment can still appear in full.

A push URL can be set or cleared. Multiple fetch or push URLs are read-only in Gitter. Use
`git remote set-url` in a terminal to change them. **Rename…** moves the remote's branches and
settings. **Remove…** opens the sheet in the table above. Both can stop part-way when another git
process holds a lock — git
renames the section but not the refs, or unsets the branches' settings but keeps the refs — and
Gitter reads the repository back and says exactly what was left and how to finish: rename it
back, or remove it again. A remote with no URL (only a fetch refspec, say) appears in the sidebar
marked "no URL": Edit URL… gives it one, and until then every fetch, push and prune is off with
the reason — git would use its **name as a path** (measured: a directory of that name in the
working tree was fetched from, and had a branch deleted by a push).

**What stays a terminal job.** Merging or rebasing a branch that is not checked out; force-pushing
one; editing a remote with several URLs; editing fetch refspecs; pruning on every fetch.

### Navigation

**History.** The list opens with the newest 500 commits and loads the next 500 as you scroll to
its end — ⌥↓ scrolls there — with a "Loading older commits…" row at the
bottom meanwhile; the graph carries on across each join, and the last row says "Start of
history" once git has nothing older. A refresh (a fetch, a commit, a checkout, a change on disk)
keeps every row already loaded, and another repository opens at 500 again. A click on a branch,
tag or deleted tag in the sidebar whose commit isn't loaded yet selects it at once (its header
and files show straight away), loads down to it and scrolls to it; one no branch, tag or HEAD
reaches (a stash's) stays selected with a notice saying so. The list stops at 50,000 commits —
its last row then says so, and a click on a commit further back selects it with a notice — so a
very large repository never loads everything at once.

**The sidebar.** Under Working Copy, **Recent** lists the branch you are on and then the branches
you switched to most recently, newest first, five at most — read from the switches git records
for this worktree (`checkout: moving from … to …` in the HEAD reflog), so a switch made in a
terminal shows there too; a branch deleted or renamed since is left out, and free places go to
the branches with the newest commits. **Branches** lists every local branch again, including the
recent ones: branches whose names share a first part (`feature/…`, `fix/…`) with another branch
are grouped in a folder named by it, which shows how many it holds and starts folded; inside, a
row reads the rest of the name (`ui/login`), and its tooltip and VoiceOver give the whole of it.
A branch's row does the same everywhere: one click selects its commit, a double-click switches,
and its menu is the same in Recent as in its folder. Every section but Working Copy folds from its
header's arrow, and a folded header (except Recent's) shows how many it holds: local branches,
linked worktrees, stashes, remotes (with "Other" counted as one when it is there), tags (not the
deleted ones). Which sections are folded, which folders are open and which remotes are open is
remembered for each repository, across launches; it is saved only when you fold or unfold
something, never by opening. **Stashes** shows the newest five visible entries, then "Show All 23 Stashes"
(and "Show Fewer Stashes" after it). The selected visible stash stays listed even when it is older.
Show All is for this window until another repository opens. Hidden entries live in **Hidden Stashes**
and stay out of the main count and filter matches.

**Filter.** ⌘F (Edit › Filter Sidebar) puts the cursor in the field at the top of the sidebar.
Local branches, remote branches, tags and stashes narrow as you type: every word you type must
appear, case and accents ignored (`cafe` finds `Café-menu`), a remote branch matches as
`origin/name` too, and a stash by the title its row shows or the branch it was made on. While you
filter, Recent is hidden and every section, folder and remote is shown open, with every matching
stash past the five. Clear the field to return to the previous section and folder layout.
The **Hidden Stashes** disclosure can still be opened and closed while filtering. A remote shows
only with a match. An empty section says "No matches", VoiceOver hears the count, and Working
Copy and Worktrees are never filtered. The text survives a refresh and is cleared when another
repository opens.

**Compare.** "Compare with "main"" on any local or remote branch's menu compares the branch you
are on (A) with that one (B); **Compare Branches…** (that menu, and the Repository menu) picks
both, from two lists filtered as the sidebar is. Each branch is read to its commit id once, and
everything after uses those ids, so a branch that moves meanwhile cannot mix two states. The
commit list column becomes a comparison: a bar `main ⇄ feature` with Swap and Done (Esc), the
**Changes feature brings** row, then the commits only on B and only on A, newest first, each
group with its exact count and "…and N more not listed" past 500. The changes are git's own `git
diff main...feature` — from the merge base to B — and the header names that base; two branches
with no shared history say so instead, and a criss-cross history with two merge bases says it
shows the first, as git does. A commit row shows that commit, with only Copy Commit ID in its menu:
compare is read-only. When a branch moves after the comparison was read, the bar says "feature
has moved since this comparison" with **Refresh**; a deleted one leaves only Done. Compare takes
branches only — `refs/heads/…` and `refs/remotes/…` by full name, so a tag of the same name cannot
stand in — and a click anywhere in the sidebar ends it.

![Comparing main with feature/metric-units: the bar main ⇄ feature/metric-units with Swap and Done, "Changes feature/metric-units brings (3 files)" selected, its three commits and main's two below, and the header naming the merge base above the diff of units.py](screenshots/compare.png)

**Worktrees.** With more than one worktree the sidebar has a **Worktrees** section: each row's
folder (the full path as its tooltip), its branch or "detached at <id>", and marks — this window,
changes (with a count), locked (with its reason), its folder missing, a rebase or bisect in
progress there. A branch checked out in another worktree, or held there by a rebase or bisect, has
an icon, and Switch, Delete and Fast-Forward say which worktree to open instead — a double-click
on its row says so too, before anything runs. A commit that is
another worktree's detached HEAD carries a "worktree: <folder>" pill. **Open Worktree** (or a
double-click) opens it in this window, titled "<folder> (worktree of <main>)"; Reveal in Finder and
Copy Path are beside it. The section is read after each snapshot, in its own read, so a reload
never waits for the other worktrees' `status`. A linked worktree is watched like any repository: Gitter watches its own
git directory and the shared refs, `packed-refs`, `config` and `HEAD`, so a commit, checkout or
stash there — or a branch moved from the main worktree — shows at once.

**Add Worktree…** (the section's menu, the Repository menu, or "New Worktree for "b"…" on a
branch) checks out an existing branch that no worktree uses, a new branch made first from a start
point, or a new branch tracking a remote branch — never a branch you did not choose: git itself,
handed a remote-only name, would create one. The folder defaults to `<main folder>-<branch>` beside
the main one, with Choose…, and is checked as you type: a full path, nothing there or an empty
folder, and outside every worktree. Each partial outcome is said: a branch created and then no
worktree (the branch stays, named), the upstream not set, or git's error after a complete worktree
(a `post-checkout` hook that failed). The notice offers **Open**.

**Remove Worktree…** shows a progress line while Gitter checks the worktree, then, in the same
sheet, what removing it means: its folder goes with everything in it, "The branch <b> stays", the
ignored files and folders git would delete without asking (named, with the count), and for a
detached worktree its own commits with a ticked "Keep … as" branch. git's `worktree remove` refuses
changes, a lock and the main worktree; it deletes ignored files, edits hidden by assume-unchanged or
skip-worktree, a repository nested in an ignored folder, the refs that live only in that worktree
(`refs/worktree/…`, a bisect's — and with them any commit only they hold), and — under
`status.showUntrackedFiles=no` — untracked files, all without a word (measured). Gitter refuses each of those itself, before git
runs, and shows the reason where the button would be; a worktree too large to check in 3 seconds or
half a million entries, or with a folder it cannot read, is refused too (and so is any worktree of a
reftable repository, whose refs Gitter does not read). Confirming makes the whole check again —
every ignored entry by name, so an ignored file swapped for another, which leaves their number the
same, is still caught, and the detached HEAD's commits likewise — creates the kept branches, then runs git with
`status.showUntrackedFiles=normal` and `core.fsmonitor=false`. A removal git refuses, leaves
half-done or whose outcome is not known is read back and worded with the kept branches. A worktree
whose folder is gone says so; **Remove All Missing…** takes every such worktree off git's list in
one sheet, one at a time, and reports each. `worktree prune` is never run.

![Removing a detached worktree: its path, "This deletes its folder, above, and everything in it.", the one commit only its HEAD holds with a ticked box keeping a branch at it, and in orange the two ignored entries git deletes without asking; the Worktrees section behind it](screenshots/worktrees.png)

**What stays a terminal job.** Locking, unlocking, moving and repairing a worktree (a locked one is
shown and left alone); `worktree prune`; per-worktree config; tags or commits in compare; and cherry-picking from the compare list (the
history keeps those actions).

### Windows and quitting

**One repository per window.** File › New Window (⌘N) opens an empty window of its own: each
window has its own repository, sheets, selection, network lane and automatic fetch, and the
menus (Refresh, Repository, Remotes, Stop) act on the front window — they are off with no window,
or while the front window's sheet is up. Fetch Automatically is the one app-wide setting, so it
stays reachable with no window and tells every window.

**Every open goes to a window.** A repository that a window already shows is brought to the front,
by whatever spelling of its path; nothing opens twice in open windows, so two open windows never
share an index. A window closed while it is still working is only hidden (below), so an open of its
repository brings that same window back rather than making a second one. Open Repository… (⌘O) uses
the front window if it shows nothing and opens a new one otherwise; Open Recent and a Finder open
each get a new window; a folder that is not (or is no longer) a repository makes no window: the
front window says "Not a Git repository" in its banner and keeps what it shows, and only with no
window in front does the open make one to say it in; a click on the Dock icon with no window open
shows one empty window. Open Worktree switches the window it is asked in, unless another window
already shows that worktree, which comes to the front instead. **Open in New Window**, beside it in
a worktree's menu, opens a worktree this window does not show (the main one too) in a window of its
own.

**The reopen list.** Gitter keeps its own list of the repositories that have a window
(`openRepositoryPaths`) and reopens each in its own window at the next launch, in order — macOS
window restoration is off, so no killed launch can leave saved state that restores no window. A
Finder open at launch comes first, then the list. Closing a window takes its repository off the
list, except while the app is quitting, so the list survives a quit. A path that no longer opens is
dropped. Window frames are not kept across launches; the sidebar's folding is, for each
repository (see "The sidebar" above). With System Settings ›
Desktop & Dock › "Close windows when quitting an application" off, macOS relaunches Gitter with
no window at all, every time; Gitter then asks for one itself, the way a click on its Dock icon
does, and the reopen list goes on from there (`gitter.log` has `launch: no window, asking for
one`). Closing a window that is not
working stops its automatic fetch and file watcher and cancels its reads.

**Closing a window that is still working hides it.** If a push or another write (publish, force
push, a tag pushed, a delete on a remote) is running in the window, or anything else that holds its
change slot (a commit, a merge, a rebase, a prune, a remote's rename), closing it — the close
button, ⌘W or File › Close — hides it instead: it leaves the screen and the Window menu, its
repository leaves the reopen list, and the work goes on; git is never killed mid-write. A fetch does
not keep a window: it is stopped, as before. Opening that repository again by any route (Open
Recent, a Finder open, Open Repository…, Open in New Window) brings the same window back with the
work still running there, and puts the repository back at its old place in the list; nothing runs
twice. When the work ends with the window still hidden, the window closes for real — unless it ended
with something to read (a failure, a question, a notice that must be read; a merge, cherry-pick,
revert or rebase that stopped on conflicts or part-way, said in the operation bar's own sentence; a
revert git could not commit, its changes staged and its message in the commit box), when an alert
comes first: "A closed window's change didn't finish", then `<folder>: <what it says>`, with
**Show** (the window comes back with its banner, or its operation bar) and **Close**. The alert does
not bring Gitter forward when it is in the background, and can sit behind the front app's windows;
Gitter then asks the Dock for your attention, and Show becomes the default (Return) once Gitter is
in front — while it is in the background AppKit gives the alert no default button. A Dock reopen
with only hidden windows opens one empty window, since to you the hidden one is closed.

**Closing during Hosted Review.** Finish the hosted review write, save or cancel the open
draft editor, or post or cancel the open reply before closing the window. A pending **Review
Summary** edit also keeps the window open. Finish the edit or choose **Retry Saving Summary**
when it appears. You can
copy the text you want to keep and choose **Discard Unsaved Edit…**. Close the **Open Request
Link** sheet before closing its window.

**Changes not yet resolved.** Closing a window whose Resolve Conflicts holds changes you have not
resolved asks first: "You have changes in 2 conflicted files that aren't saved. Close anyway?",
with Cancel and **Discard and Close**. **Close** in a hidden window's result alert also asks
about the draft outside a pending draft Quit. Quitting asks once, counting every window's changes,
with Cancel and **Discard and Quit**, before the question about a running push. While that quit
decision is pending, Gitter keeps the hidden window and its draft when work ends quietly or you
choose **Close** on its result alert. If Quit is called off, reopen the repository from **Open
Recent** or Finder to return to the window and draft. A separately confirmed **Discard and Close**
still discards that window's draft.

**Quitting while Git is working.** ⌘Q, the Dock's Quit and a logout's quit all go through one path.
When a local write is running, **Finishing Git operations** lists the work by repository, including
hidden and minimized windows. This covers writes such as commits, merges, discards and confirmed
remote housekeeping such as pruning or renaming a remote. Gitter waits for Git, the repository
refresh and the result. **Cancel Quit** leaves Gitter open and lets the work finish. If the wait
reaches ten minutes, Gitter calls off Quit and says which work is still running. A second ⌘Q
during the wait leaves the same panel up. Finish or cancel Quit before starting another write.

- **Git operations finished** shows the results. A successful commit is reported when Git accepts it.
  **Keep Open** is the default. Choose **Quit Gitter** to proceed through the sheet, draft and
  network checks below.
- **Git operations need attention** means Gitter has called off Quit. Choose **Show Repository**
  for an affected repository to see the error, conflicts, follow-up confirmation or recovery
  action. If the operation stopped part-way or Gitter could not verify the result, inspect the
  repository before retrying because Git may already have changed it. Use the operation bar or an
  offered **Undo Discard** or **Apply and Keep Stash** to recover as needed.

**Quit with a sheet up.** A confirmed clipboard patch still being applied, a hosted review write,
an open hosted draft or reply editor, or a pending **Review Summary** edit stops Quit. Let the
write finish, settle the editor, or recover the summary before trying again. When Quit proceeds, Gitter
closes ordinary sheets in each window (what was typed in them is lost) and waits until AppKit shows
none. If a sheet has not closed after 2 seconds, the quit is dropped with a beep
(`quit: a sheet did not close`).

**Quit with the network busy.** If a push or another remote write (publish, force push, a tag
pushed, a delete on a remote) is still running in **any** window when Quit proceeds, the alert offers
**Wait**, **Stop and Quit** or **Don't Quit**. It appears on that window, brought forward if it was
hidden, or as a separate alert if it was minimized. When Quit proceeds, Gitter stops ordinary
fetches, including the fetch phase of a pull. **Wait** lets the remote write finish and calls off
Quit if any network work is still running after ten minutes. **Stop and Quit** asks Git to stop
and proceeds after a short wait. The remote may already have accepted the write.

If a remote write was already running when you asked to quit and ends with a problem before the
network question or while you choose or use **Wait**, Gitter calls off Quit and lets any
follow-up fetch check what changed on the remote. This includes a successful write whose result
Gitter could not verify. Choosing **Cancel** on the draft question or **Don't Quit** also keeps
the original write result available. Read it in the repository window. If the banner or notice
cannot keep the full result visible, an alert names the repository and gives the details. A
hidden window's result alert can already have reported it.

**The quit Apple Event** (the Dock's Quit, a logout, a shutdown) is answered once Gitter has decided.
A quit called off answers `userCanceledErr` (−128), so a logout learns that Gitter stopped it. A
quit that goes ahead answers 0 before Gitter exits.
