# Architecture and decisions

remile. is a native macOS workspace. One Swift executable shares the following components.

| Area | Owners | Boundary |
| --- | --- | --- |
| Native readers and persistence | `ReadingSession`, PDF/Markdown sessions | Keep unsaved edits and document identity. Save/Discard owns persistence |
| LaTeX authoring | `TeXProject` and focused compiler/history/outline helpers | Own the active project and buffers. External processes build snapshots |
| Citation checks and Surf | `TeXUsageReview`, `ReferenceCitationLookup`, `SurfDownloadTray` | Read active build records, batch public metadata and verify PDFs before saving |
| Extensions | `ExtensionsWorkspace` and the Copilot, Remarkable and Zotero folders | Keep provider code separate. Share folder selection controls and document digests |
| Overleaf library | `OverleafLibrary`, `OverleafLocalCopies` | Account catalogue, on-demand worktrees and sync-checked disk cleanup |
| Web account access | `OverleafWebIdentity`, `OverleafWebClient`, `OverleafSignInSession` | Per-profile web session with an allowlist for on-demand project listing and tags, threads, ranges and source anchors |
| Current source synchronisation | `OverleafGit`, `OverleafGitSync`, `OverleafOnlineWorkspace` | Versioned Git transport, worktree fingerprints, isolated review copies and normal pushes |
| Online lifecycle | `OverleafOnlineWorkspace`, `OverleafSyncRecovery` | One Git writer, offline work, bounded managed recovery and buffer reconciliation |
| Network policy | `NetworkAccessGate` | Reject and cancel app-owned network operations. No operating-system firewall claim |
| Local automation | `EditorCLI`, `EditorBridge` | Structured responses, explicit document identity and expected hashes for edits |

## Design principles

Use native macOS APIs and focused source modules. Add dependencies only when they solve a demonstrated need.

Keep document identity, unsaved buffers and user decisions separate from disposable previews and caches. Save and export have explicit destinations.

Online and local editing use the same project files. Git publishes linear snapshots using normal pushes. Rejecting a suggestion restores the source through the active sync mode and verifies it before clearing the suggestion. Recovered drafts stay on this Mac.

Full-project validation and reconciliation prepare an immutable plan away from the main actor. Installation checks the captured project and edit/file revisions, then verifies touched unbuffered files before writing. New typing invalidates the plan rather than being overwritten. Unchanged installs preserve the current PDF. File writes and final attachment checks remain synchronous.

Recovery uses one pending stage per connection and object-ID receipts. Completion retains three managed references. A 256 MiB preflight budget limits new preparation without deleting unresolved work. Legacy unlabelled recovery data and Git's object database are outside automatic expiry. Identical blobs share memory within one resume operation only. See [the Overleaf guide](workspace/overleaf.md#recovery-copies) for the storage boundaries.

Search prepares document structure and scientific aliases during indexing. It stores a replaceable numeric ranking cache locally. Changed documents update their derived text, and global ranking weights are recomputed when needed.

The CLI uses the same document operations as the interface. Editing requires explicit targets and matching revisions. Online work passes through the shared network gate.

## PDF files and notes

`ReadingSession` checks file metadata when a PDF regains focus or its tab is selected. Changed bytes are read off-main and applied only if the document and refresh request are still current. Pending edits and unfinished notes block automatic replacement. Reload requires confirmation before discarding them. A live reading anchor protects the page and position while PDFKit replaces its document. There is no polling timer or additional disk cache.

PDFKit access stays on the main actor. Reply import yields between pages and stops when cancelled. Note search retains a matching reply’s conversation. New highlights keep their quotation in page geometry rather than automatic comment text. Imported comments remain intact. See [the PDF guide](workspace/pdf.md#work-with-other-pdf-apps) for opening files in other apps and keeping both edited versions.

## Development checks

Focused checks live in `tools/check_*.sh`. Use temporary fixtures and an external output directory. Check changed behaviour without repeating unrelated validation. Builds, installation and live-service checks are separate actions.


## Bounded editor assistance

Find uses one local source snapshot while its bar is open. Searches are debounced and run away from the UI thread. Results hold at most 20,000 matches. Replace All is unavailable for a truncated result, and source changes invalidate a pending replacement. A regular-expression search has a progress deadline. Very large sources or replacement output are rejected with a short message. Closing the bar cancels work and releases the snapshot. The current implementation limits search input to four million UTF-16 units and replacement output to twice that size.

Project completion is a lazy actor-owned index over existing TeX, style and class buffers. It prioritises the selected file and main document within a limit of 128 files, with a 256,000 UTF-16 unit prefix per file and two million units overall. Unchanged prefixes reuse parsed labels, definitions and package declarations. It does not create a language-server process, crawl TeX installations or request a network service. A definition beyond the budget can be absent from suggestions without affecting compilation.


The PDF sidebar avoids per-frame document resizing when it opens or closes. The panel alone fades and moves for 180 ms, with one document resize at each endpoint. Rapid reversals cancel pending hide work. Thumbnail jobs are cancelled when the pane is hidden. Recent bitmap previews use a least-recently-used cache capped at 8 MiB and 32 entries. Weak page references avoid retaining closed PDF documents. Rotation and document-edit revisions invalidate cached previews. This cache limit does not bound PDFKit's own memory use or the entire application.
