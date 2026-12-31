# Overleaf Git synchronisation

remile opens a cached copy, restores any locally saved edits, then checks Overleaf when online. Git fetches remote changes and reconciles them with the local files.

| If you see | What to do |
| --- | --- |
| Cloud with a check mark | Hover to see when Overleaf last confirmed a sync. |
| **Offline** | Wait for the connection to return. |
| Warning icon | Hover to see why sync paused or why a local save failed. |
| **Review changes** | Compare versions. remile keeps recovery copies when it cannot merge safely. |
| Draft marker in the source margin | Click to read your saved text near the current edit. Scroll for more or select text to copy it. |

## Choose between overlapping edits

When **Review changes** offers **Conflicts**, choose **This Mac** or **Overleaf** for each highlighted section. Independent edits from both sides stay in the combined text. **Compare** lets you choose a whole file instead. This replaces any section choices for that file. Files with a deletion or ambiguous conflict markers require a whole-file choice.

Choose **Preview combined** to read the result. Once you have resolved every file, choose **Apply combined changes** and then **Update this Mac** or **Publish to Overleaf**. Updating this Mac keeps the result locally until the next sync. Automatic draft recovery works separately.

## When changes sync

remile queues edits after one second of quiet, or after eight seconds of continuous typing. During active collaboration, automatic checks start at least eight seconds apart. A local or remote edit keeps the faster schedule active for 45 seconds. Idle editors check every 30 to 60 seconds.

**Compile** builds the current editor contents on your Mac and brings the next sync check forward. **Sync now** requests an immediate check. Both respect a server cooldown. Leaving the editor pauses automatic checks after one final attempt to send outstanding edits. Checks resume when you return.

Connection failures trigger retries. Rate limits pause automatic attempts for at least five minutes. Reconnecting brings network retries forward while respecting the server cooldown.

With experimental live sync, interrupted attachment downloads retry in the background while source edits continue to sync.

If the connection drops, the project stays open while remile retries. You can continue working in another workspace and return to the project from the navigation bar.

## If work is interrupted

remile merges independent edits and clear file moves. When text overlaps, remile keeps Overleaf’s text where the edits overlap and saves the full local draft. If a browser edit overlaps a recent upload, remile also saves the version it sent. An edit to a deleted file, a competing move or rewritten Git history can require review. If a file move leaves an empty folder in Overleaf, remove it there after sync. [Overleaf Git limitations](https://docs.overleaf.com/integrations-and-add-ons/git-integration-and-github-synchronization/git-integration/advanced-git-operations#known-limitations)

remile saves a local recovery copy as you type. Quitting normally allows up to five seconds for a final sync. After an interrupted quit or a dropped connection, reconnect and reopen the project to recover local edits and check for changes on Overleaf. [Recovery copies and storage limits](workspace/overleaf.md#recovery-copies)

If a draft overlaps changes in the cached source or its file has disappeared, remile keeps the draft on this Mac and opens the project for editing. Use **Open recovered drafts** to review and copy the saved text. Move the recovered copies to another folder before freeing up the project’s local storage.

[Overleaf workspace](workspace/overleaf.md#sync-changes) · [CLI workflows](cli.md#common-workflows)
