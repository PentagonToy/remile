# Online Overleaf synchronisation

remile checks Overleaf before opening an editor. Git fetches missing data and remile reuses the cache when it already matches. If it differs, the Overleaf version replaces it.

| If you see | What to do |
| --- | --- |
| **Saved** | Keep working. Hover to see when Overleaf last confirmed a sync. |
| **Offline** or **Sync delayed** | Wait for sync to resume before editing. |
| **Couldn’t save** | Hover over the message to see why the local save failed. |
| **Review needed** | Open **Review changes**. remile keeps recovery copies when it cannot merge safely. |

## When changes sync

remile queues edits after five seconds of quiet or twenty seconds of continuous typing. Automatic requests stay at least fifteen seconds apart. Open, idle projects check for changes every thirty to sixty seconds. Recent remote edits keep that interval at fifteen seconds for two minutes. Hidden workspaces pause automatic checks. Use **Sync now** for an immediate check.

Connection failures trigger retries. Rate limits pause automatic attempts for at least five minutes. Reconnecting brings network retries forward while respecting the server cooldown.

After repeated failures, you can wait or return to your workspace if your edits have synced. If Overleaf is still waiting for edits, remile keeps the project open. The **Work offline** toolbar button asks before closing Overleaf and waits for pending edits to be confirmed.

## If work is interrupted

remile merges independent edits and clear file moves. Overlapping edits, an edit to a deleted file or a competing move can require review. If a file move leaves an empty folder in Overleaf, remove it there after sync. [Overleaf Git limitations](https://docs.overleaf.com/integrations-and-add-ons/git-integration-and-github-synchronization/git-integration/advanced-git-operations#known-limitations)

Check the last remote confirmation before closing. Reopening starts from Overleaf and discards changes left only in the local cache. [Recovery copies and storage limits](workspace/overleaf.md#recovery-copies)

If you have an older web-only copy, add a Git connection and compare any unpublished work before removing the old copy.

[Overleaf guide](workspace/overleaf.md) · [CLI workflows](cli.md#common-workflows)
