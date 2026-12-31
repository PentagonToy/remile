# Overleaf

Open your Overleaf projects in the remile editor. remile keeps a copy on your Mac, restores your editing position and syncs changes through Overleaf’s Git integration by default.

## Open projects

1. Open **Overleaf** from Home and sign in to see your account’s projects and tags.
2. Double-click a project. remile downloads it on the first open and then uses the copy on this Mac.
3. If prompted, create a Git token in Overleaf and enter it once for that account. The project opens after you connect.

Overleaf Git access requires Premium for you or the project owner. **Open in Browser** opens the project on Overleaf’s website. To connect a copy that already has local files, choose **Connect Git** from its sync menu. remile checks that the files match before connecting the copy. Install TeX locally to compile projects in remile.

## Manage accounts

Open the account menu and choose **Manage accounts…**. Select an account in the sidebar or, in a narrow window, from the menu at the top. You can rename it, set its plan or save a Git token. Removing an account deletes its local projects, history and unpublished edits from this Mac. The projects on Overleaf stay online.

## Experimental live sync

Turn on **Overleaf live sync** in **Extensions** and confirm the notice. remile uses your existing Overleaf sign-in to sync edits to existing text files. Turn it off in **Extensions** to return to Git sync. Git requires an eligible project and a connected Git token.

Live sync shares your current file and cursor position with collaborators. Click the initials beside Sync to open **People online**. In a narrow window, click the count. Choose a name to jump to that person’s cursor. A name without a cursor position stays visible in the list. Git sync keeps your cursor private.

If a local edit exceeds the 2 MB limit for live source, use **Open held file** in the sync menu. With several held files, choose one under **Files held locally**. Other files continue to sync. When a held file fits the limit again, remile reconciles it with the latest Overleaf revision.

Use **Replace file…** or **Move to Trash** in the project file tree to replace or remove an existing attachment such as a PDF. remile keeps a recovery copy and sends the change when you are online. It checks the Overleaf copy before sending and holds your change if someone has already edited the file. Overleaf can still accept another edit between this check and the write. Find saved versions under **Open recovered drafts** in the sync menu.

Use Overleaf or Git sync to add and move files, or to make other file tree changes. Choose **Sync now** to check files that still differ. When an attachment needs review, choose which copy to keep. Use **Review** to accept or reject single changes after the source has synced. [Overleaf terms](https://www.overleaf.com/legal#acceptable-use-policy)

## Free up disk space

Close projects before removing their local copies. Choose **Free Up Space…** in the library toolbar to select one or more copies, or start with a single project from its context menu.

The list shows disk usage for each copy. remile checks Git copies against Overleaf and keeps them on this Mac if they contain unsynced edits or recovered drafts. You can also select a download without Git. Its sync status is unverified, and any local edits move to Trash with the copy. Choose **Move to Trash** to remove the selected downloads. The projects stay available in Overleaf. Empty Trash to reclaim the space used by the downloads.

## Move a project to Overleaf Trash

Right-click a project and choose **Move to Overleaf Trash…**. The project moves to **Trashed Projects** in your Overleaf account. Collaborators can still open it, and any download on this Mac stays available for local storage management. Choose **Undo** in the remile library or restore the project from Overleaf’s **Trashed Projects**.

## Sync changes

remile restores local edits when it opens a cached project and checks Overleaf for changes when online. Returning to the library or quitting normally also tries to sync outstanding edits. Changes in older cached copies may need review before their first sync.

Hover over the sync control beside **Compile** to see its current status. Choose **Sync now** for an immediate check. remile combines independent edits, including edits in different sections of the same file. When text overlaps, remile keeps Overleaf’s text and saves your draft under **Open recovered drafts**. Changes such as competing moves can still need review. In **Review changes**, use the arrows to step through changes within a file. [Sync timing and recovery](../overleaf-realtime.md)

The [file tree](latex.md#find-your-way) and [source editor](latex.md#find-and-complete) work as in local LaTeX. Drop a folder into **Files** to add its contents. Empty folders stay on this Mac until they contain a file.

Compilation runs on this Mac and brings the next sync check forward when available. If the project builds on Overleaf's website but remile reports a missing package, check your [local TeX setup](latex.md#when-a-build-needs-attention).

### Recovery copies

When you reopen a project from the experimental sync in v0.0.1, **Open recovered drafts** includes any unconfirmed text remile can recover from its local WebSocket checkpoint. It keeps that text in a separate copy for review.

remile keeps one pending recovery copy per project and up to three managed references after a successful sync. A 256 MiB preflight budget pauses new preparation when space is insufficient and preserves pending work. Existing Git history and older unlabelled recovery copies have separate lifetimes.

## Review and reply

Choose **Review → Enable review** for comments and tracked suggestions. Review uses Overleaf’s private web interfaces in a separate web session. Use **Refresh** for a new snapshot or **Review actions** to disable access. The same setting applies to CLI review requests.

Under **Comments**, choose **Reply** in an open thread. **Send reply** posts to your collaborators on Overleaf. Switching files or hiding Review keeps the draft with the open project. Use **Current file** to see its comments and changes.

Comments and changes follow the manuscript through literal `\input`, `\include` and `\subfile` commands. Entries without a known location come last. When several reviewers have contributed, choose a name under **All reviewers** to see their changes and every conversation they joined.

Markdown and JSON exports follow the reviewer selection across the project, including resolved threads. **Full review with sources** always includes all reviewers and the text sources.

Select a card’s file path to jump to the source. Once sync is confirmed and the location still matches, use ✓ or × to act on a single suggestion. Accepting keeps the suggested text. Rejecting restores the previous text and clears the suggestion after Overleaf confirms the edit. Handle moved or grouped suggestions in Overleaf. Git updates can move or remove review markers.

In **Ask**, use **Attach Overleaf feedback** to prepare notes and source excerpts for a question. You choose when to send it.

## Hand a project to an agent

Right-click a cached project and choose **Copy project ID**. The [CLI](../cli.md#overleaf-projects) reads open editor buffers, source hashes and the sync state last seen by remile.

## Buttons at a glance

| Button | What it does |
| --- | --- |
| **Sync now** | Checks Overleaf and reconciles source. Approve Keychain access if macOS asks. |
| **Review changes** | Compares changes when file operations or Git history need a decision. |
| **Overleaf sync** | Shows sync status and opens the menu for sync, projects, the Git token and recovery copies. |

[Workspace overview](../workspace-layout.md)
