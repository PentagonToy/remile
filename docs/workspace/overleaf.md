# Overleaf

Use Overleaf in remile while connected to the internet. remile restores cached edits on open, syncs eligible projects through Overleaf’s Git integration and compiles on your Mac.

## Browse and download projects

1. Open **Overleaf** from Home and sign in to see your account’s projects and tags. Choose a grid or list.
2. Double-click a project to open it. remile downloads missing changes and reuses the cache when it already matches Overleaf.
3. If prompted, create a Git token in **Overleaf → Account settings → Git integration**. To connect a project by URL, choose **+ → Add by link**.

**Cached on this Mac** means remile can reuse already downloaded files. Opening a project from the Overleaf library requires an internet connection. If a copy has no Git checkout, choose **Connect Git** from its sync menu. remile checks that the files match before connecting the copy. Projects without Git access can be edited in Overleaf in your browser. Install TeX locally to compile.

## Free up disk space

Close projects before removing their local copies. Choose **Free Up Space…** in the library toolbar to select one or more copies, or right-click a card to start with it selected.

The list shows disk usage for each copy. remile checks each copy against Overleaf before moving it to Trash. It keeps copies with unverified files, unsynced edits or recovered drafts. Eligible copies move to Trash. Empty Trash to reclaim the space.

## Sync changes

remile restores local edits when it opens a cached project and checks Overleaf for changes when online. Returning to the library or quitting normally also tries to sync outstanding edits. Changes in older cached copies may need review before their first sync.

Hover over the sync control beside **Compile** to see its current status. Choose **Sync now** for an immediate check. remile combines independent edits, including edits in different sections of the same file. When text overlaps, remile keeps Overleaf’s text and saves your draft under **Open recovered drafts…**. Changes such as competing moves can still need review. In **Review changes**, use the arrows to step through changes within a file. [Sync timing and recovery](../overleaf-realtime.md)

The [file tree](latex.md#find-your-way) and [source editor](latex.md#find-and-complete) work as in local LaTeX. Drop a folder into **Files** to add its contents. Empty folders stay on this Mac until they contain a file.

Compilation runs on this Mac and brings the next sync check forward when available. If the project builds on Overleaf's website but remile reports a missing package, check your [local TeX setup](latex.md#when-a-build-needs-attention).

### Recovery copies

remile keeps one pending recovery copy per project and up to three managed references after a successful sync. A 256 MiB preflight budget pauses new preparation when space is insufficient and preserves pending work. Existing Git history and older unlabelled recovery copies have separate lifetimes.

## Read review notes

Choose **Review → Enable review** for comments and tracked suggestions. Review uses Overleaf’s private web interfaces in a separate web session. Use **Refresh** for a new snapshot or the export menu to disable access. The same setting applies to CLI review requests.

Select a card’s file path to jump to the source. Once sync is confirmed and the location still matches, use ✓ or × to act on a single suggestion. Accepting updates its review status. Rejecting restores the text through Git, then clears the original suggestion marker after verification. Handle moved or grouped suggestions in Overleaf. Git updates can move or remove review markers.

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
