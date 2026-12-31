# CLI

Run `remile --help --find "edit note"` to find examples by task, or `remile help --find "edit note"` for the same results in JSON. Use `remile --help` for the command list and `remile reference detach --help` for an action's options. In the app, open **User guide → Command line** to copy the bundled help command.

Commands return JSON by default. Pass `--json` before the command, before its action or path, or after its options to keep JSON when requesting rendered text or terminal help. A rendered-text request without `--json` prints the text directly. `remile version` reports the application version.

For a focused edit, list paths with `files` or `shelter list`, then read the match with `--find TEXT --lines 12`. Reuse the revision from that response to preview the edit with `--dry-run`.

Put input paths before options. Paths are absolute unless a command specifies a project-relative source file. Quote values containing spaces. Use `--option=value` for a value that starts with `--`, or separate a Library Search query from its options with `--`. Unknown, repeated and incomplete options fail before dispatch. Source offsets are non-negative UTF-16 values, and `--length` requires `--start`. The expected SHA-256 must match the lowercase hash returned by `read`.

## Install the command

The application includes `Contents/Resources/CLI/remile`. For a local DMG installation in `/Applications`, add a symlink in a directory on your PATH:

```sh
mkdir -p "$HOME/.local/bin"
ln -s /Applications/remile.app/Contents/Resources/CLI/remile "$HOME/.local/bin/remile"
remile version
remile status
```

Keep an existing command if that name is already in use. Homebrew manages its CLI link through the cask. The bundled launcher resolves the installed app location and calls the same native CLI used by `tools/remile`.

## Open a document

```sh
remile open /absolute/document.pdf --show
remile documents
remile status --target TARGET_UUID
```

`--show` starts remile when needed. `open` acknowledges the request while the document loads. Use `documents` to find the new session, then check its `status`. For PDFs, `pages` becomes positive when a readable document is loaded.

A timeout does not prove that an operation failed. Read the current document or status before retrying a write.

## Common workflows

Use IDs returned by the preceding command in place of `LIBRARY_UUID`, `RECORD_UUID` and `overleaf:PROJECT_ID`.

### Read a document or project by ID

Copy the document or project ID from **Recent documents** or the Overleaf library. Give the ID to an agent that can run the `remile` CLI on this Mac.

```sh
remile read --id local:UUID
remile read --id overleaf:PROJECT_ID
remile read --id overleaf:PROJECT_ID --file contents/methods.tex
```

`files` and `folders` list relative paths. For projects, `root` gives the local folder and `main` identifies the LaTeX entry point when known. Each entry in `sources` contains the full UTF-8 `source`, its `sha256` and its `origin` (`editor-buffer` or `disk`). Markdown returns one source. Projects list figures and other assets without returning their bytes.

The command works with the app closed. An open editor supplies its current buffers, including unsaved changes. If the document is open in several windows, use `--target` from `documents`. If an Overleaf ID has several connections, use `--connection` from the response. Download a **Cloud only** Overleaf project in the app before reading it from the CLI. Overleaf reads use the downloaded copy and report `lastSyncedAt` and `remoteFreshness: not-checked`. The command does not open documents, compile or sync.

Reads are limited to 4 MB per source, 32 MB total and 2,000 text files. Use `--file` to read one source while still listing the project structure.

### Plan a five-page revision

> Read this document (ID: local:UUID) and show me how to fit it into five pages.

Start with `remile read --id ID`. Follow `main` and its included files in reading order. Return the highest-impact cuts with file and section names. Look for repeated explanations, figures that duplicate the prose and details that can move to supplementary material if the venue allows it. Preserve the methods needed to reproduce the work, the main results and their supporting citations.

For a LaTeX or Overleaf project, check the page limit with the submission template, including the venue's rules for references and appendices. For an open project, use its returned `target` to export the current source and assets with `remile export --kind source --target TARGET_UUID --output /absolute/new-project.zip`. Extract the ZIP into a scratch directory. For a closed project, copy the returned `root` to a scratch directory. Try the cuts in the copy and leave the original manuscript untouched.

```sh
remile build /absolute/scratch-project --main main.tex --output /absolute/new-build
remile pdf-read /absolute/new-build/Build/main.pdf --page 1
```

Use the entry file from `main` and the PDF path from the build response. A successful build requires local TeX tools. Check `pages` for the PDF total and apply the venue's counting rules. Source-only recommendations give an estimate. Markdown needs a chosen PDF layout to verify the page count.

### Find missing citations

> Read this document (ID: overleaf:PROJECT_ID) and flag missing or weak citations.

Start with `remile read --id ID`. For LaTeX, compare citation keys in the included sources with the active bibliography and use build diagnostics to confirm unresolved keys. Then review claims that depend on prior work, such as comparisons, adopted methods and novelty statements. Report the file and line or section, quote the claim briefly, and say what evidence it needs.

Use the local Reference library to look for supporting work. Choose a library from `remile reference libraries`, then inspect a candidate and read the relevant page of its attached PDF.

```sh
remile reference suggest --library LIBRARY_UUID --query "method or claim"
remile reference show --id RECORD_UUID
remile reference evidence --id RECORD_UUID --attachment ATTACHMENT_UUID --page 1
```

A search hit is a candidate. Recommend a citation once its source supports the claim and identify the supporting passage. Flag gaps that require a broader literature search when the local library lacks evidence.

### Find a passage and read its page

```sh
remile library-search "combustion" --no-boost --limit 5
remile pdf-read /absolute/paper.pdf --page 12
```

Take the path and page number from the search response. `pdf-read` returns text without changing the editor. Search reports `searchScope` as `main-text` or `all-text`, following Settings → Search.

### Add a paper and obtain its citation

```sh
remile reference libraries
remile reference import --library LIBRARY_UUID --source-file /absolute/paper.pdf
remile reference citation --id RECORD_UUID --kind latex
```

Use the imported record ID for the final command. It returns citation text to paste into the manuscript. It does not insert text or change a project bibliography by itself.

### Inspect a connected project before editing

```sh
remile overleaf list
remile overleaf show --id overleaf:PROJECT_ID
remile overleaf read --id overleaf:PROJECT_ID --file main.tex
```

Check the reported local sync state before making changes. These reads do not pull, publish or confirm a fresh remote snapshot. Open the app to connect and review changes.

### Review Overleaf file conflicts

With the project open and Live Sync connected, use `overleaf file-conflicts` to list files waiting for review. Add `--file` to read the current revision, sizes and text previews where available. To apply several choices together, pass a JSON array to `resolve-files`. Each object has a `path`, the returned `revision` and a `keep` value of `local` or `overleaf`.

```sh
remile overleaf file-conflicts --id overleaf:PROJECT_ID
remile overleaf file-conflicts --id overleaf:PROJECT_ID --file figures/plot.pdf
remile overleaf resolve-files --id overleaf:PROJECT_ID --source-file /absolute/choices.json
```

The response lists applied paths. If a reviewed file changed or a transfer failed, check `failedPath` and review the current copies before trying that file again. Local choices use the same upload queue as the editor.

### Find and edit a Shelter note

```sh
remile shelter list --folder Papers --query methods
remile shelter read --file Papers/methods.md --start-line 20 --lines 12
remile shelter edit --file Papers/methods.md --find 'Draft results' --replace 'Results' \
  --expected-sha256 HASH --dry-run
```

The read response returns a line range and the hash of the full note. Use `--find "Methods"` to start at the first literal match. Pass the hash back when editing. Omit `--dry-run` to apply the edit. Edits to open notes use the editor buffer and support Undo when the editor is ready. Edits to closed notes save directly and check the hash again before writing.

Use `shelter create`, `mkdir`, `move`, `rename` and `trash` to organise the vault. Paths are relative to Shelter, and `--to .` moves an item to its root. These commands also work with the app closed. Use `shelter open --file PATH --show` to open a note in the app.

```sh
remile shelter move --file Drafts --file Notes.md --to Archive --dry-run
remile shelter trash --file Old.md --file Superseded --dry-run
```

Repeat `--file` for several notes or folders. If a folder and one of its contents are both selected, the operation applies to the folder once. Remove `--dry-run` to apply the move or send the items to the macOS Trash.

### Manage extensions

Run `remile extensions list` for extension IDs and status, or `remile extensions show --id ID` for one extension and its available commands. Add `--format text` to read either response in the terminal. The response's `setStates` lists the states you can apply with `remile extensions set --id ID --state on|off` without additional options, even with the app closed. Use `remile extensions open --id ID --show` to highlight the provider's controls for sign-in or first-use confirmation.

Obsidian accepts `remile extensions connect --id obsidian --vault /absolute/vault` and `remile extensions disconnect --id obsidian`. For GitHub Copilot, `remile extensions open --id copilot --show` opens **Settings → AI**. The Copilot CLI commands also report word completion, evidence search and LaTeX fixes separately and let you pause or resume a saved connection. Overleaf live sync uses an unofficial connection that may result in account restrictions. To turn it on from the CLI, review the notice in `remile extensions show --id overleaf-live-sync` and add `--acknowledge-live-sync` when you accept the risk.

### Read part of an editor or source file

```sh
remile documents
remile read --target TARGET_UUID --file sections/methods.tex --find "Results" --before 3 --lines 12
remile read /absolute/notes.md --start-line 20 --lines 12
```

Use `--start-line` or `--find` with `--lines` for a source excerpt. Add `--before N` to a search to include up to N preceding lines in the same excerpt. The lines count towards `--lines`. The result gives `nextStartLine` when more lines are available, the excerpt's UTF-16 range and the revision hash used by edit commands. For saved LaTeX or Overleaf project IDs, include `--file` to choose one source. Absolute source paths read the saved file. If `truncatedLine` is true, the selected line exceeded the excerpt limit.

Use `remile create-file /absolute/new.md --text "Draft"` to write a source file, `remile create-file /absolute/draft.docx --text "Draft"` for a Writer document, or `remile new-project /absolute/manuscript` for the standard LaTeX template. These commands create files without opening an editor window and protect existing files. Use `remile open /absolute/path --show` to open the result.

### Edit a saved source file or DOCX

```sh
remile read /absolute/notes.md --find "Draft" --lines 6
remile edit /absolute/notes.md --find "Draft" --replace "Revised" --expected-sha256 HASH --dry-run
remile edit /absolute/notes.md --find "Draft" --replace "Revised" --expected-sha256 HASH
```

Pass a text file directly, or use a project path with `--file sections/methods.tex`. Replace inline text with `--replace`, or supply it from an absolute UTF-8 `--source-file`. This form saves to disk after checking the revision again. If the file is open in remile, the response gives the editor target and a ready-to-run `read` command.

Use the same commands with a saved `/absolute/draft.docx` that is closed in Writer. Read with `--find` and `--lines` for a passage and use the returned DOCX file hash for the edit. The original stays untouched if the edit would require exporting a separate copy. Signed DOCX files cannot be edited in place.

### Edit a source in the open app

Use `remile edit --help` or `remile create-file --help` for readable usage. Use `remile help edit` or `remile help create-file` for JSON. Get the target ID from `remile documents`. The current buffer may contain unsaved changes, so use the SHA-256 from the running editor.

```sh
remile documents
remile read --target TARGET_UUID --file main.tex
remile edit --target TARGET_UUID --file main.tex --find '\date{Draft}' \
  --replace '\date{\today}' --expected-sha256 HASH --dry-run
remile edit --target TARGET_UUID --file main.tex --find '\date{Draft}' \
  --replace '\date{\today}' --expected-sha256 HASH
remile save --target TARGET_UUID
remile compile --target TARGET_UUID --wait
```

`edit` supports Writer, LaTeX and Markdown buffers. A literal `--find` must match exactly once. Use `--start` with an optional `--length` for an explicit UTF-16 range. Omit the length to insert at the offset and use `--replace ''` to delete the selected text. Use `--find=--literal` or `--replace=--literal` for a value that starts with `--`. The response reports hashes, whether the text changed and the edited range. Dry runs use the same checks and leave the editor buffer untouched. Applied edits support Undo and keep the active file in place. In Writer, omit `--file` and choose a range of text outside inline objects. New text inherits formatting at the start of the range, and untouched text keeps its formatting. A Writer dry run reports the current document revision as `sha256` and the proposed plain text hash as `proposedTextSHA256`.

For whole-buffer replacements, use `remile replace --target TARGET_UUID --file main.tex --source-file /absolute/revised-main.tex --expected-sha256 HASH`. The in-app Reference picker is available when a citation and its bibliography need to be updated together.

```sh
remile create-file --target TARGET_UUID --file acronym.tex --text '% Acronyms'
remile read --target TARGET_UUID --file acronym.tex
```

`create-file` creates a `.tex`, `.bib`, `.sty` or `.cls` source in an existing project folder. Use `--source-file` for initial contents from a UTF-8 file or omit the content option for an empty source. It immediately writes to the project working copy, or to the working copy of a draft, and adds the source to the file list. For connected Overleaf projects, publication follows the existing sync workflow.

| Error code | What to do |
| --- | --- |
| `source_conflict` | Read the file again and review the edit against the new source. `currentSHA256` identifies that source. |
| `file_not_found` or `folder_not_found` | Use `files` to check the project path. |
| `compile_in_progress` or `editor_busy` | Wait for compilation, sync, review or composition to finish. |
| `match_not_found` or `ambiguous_match` | Read the source and use a longer literal or an explicit range. |
| `invalid_range` | Choose UTF-16 offsets on character boundaries. |
| `file_exists` | Read the existing file or choose another name. |
| `target_not_open` or `wrong_document_type` | Use `documents` to choose an open, supported target. |
| `request_timeout` | Check the current document state before retrying. |

`status`, `read --target` and `diagnostics` inspect the running app through the same document sessions as the UI. For a loaded PDF, `status` reports its page count and one-based `currentPage`. A value of zero means no loaded PDF page is available. `reference citation` returns text. It does not simulate a click in the editor. `overleaf show` reports the locally observed Git sync state, not an independently verified remote snapshot.

### Wait for a LaTeX build

```sh
remile compile --target TARGET_UUID --wait --json
```

With `--wait`, success means that this build produced a current PDF. The JSON includes the build ID, target, PDF path, page count and diagnostics. A failed, stopped, superseded or stale build returns a nonzero exit status. Commands can still inspect the editor while the CLI waits. A wait timeout leaves the build running. Use `status` or `logs` to check the result before starting another build.

Use `compile` without `--wait` to start the build and return immediately. Its success response confirms that the editor started a build.

## Document tools

These commands run independently of the application window. Output paths identify new files.

| Command | Result |
| --- | --- |
| `combine /path/one.pdf /path/two.pdf --output /path/new.pdf` | Combine PDFs in argument order |
| `combine /path/one.md /path/two.md --output /path/new.md` | Append Markdown sources in argument order |
| `compress /path/input.pdf --output /path/new.pdf` | Compress a PDF. Report original and output bytes |
| `compress /path/input.pdf --output /path/new.pdf --quality small --grayscale` | Select small, balanced or high quality and optional grayscale |
| `inspect /path/project` | List project files and main-document candidates |
| `build /path/project --output /path/new-directory --main main.tex` | Compile captured project sources |
| `build /path/project --output /path/new-directory --submission-check` | Check bibliography independence with fresh pdfLaTeX passes |
| `comments /path/input.pdf --output /path/comments.md` | Export PDF review comments as Markdown |
| `comments /path/input.pdf --format json` | Read comments and reply relationships as JSON |
| `doctor` | Report TeX tools and configuration |

Combine accepts PDFs together or Markdown files together. Markdown output uses `.md`. Compression and PDF combination preserve their input files.

## Surf

`remile surf search --query "paper title"` returns matching titles, authors, publication, year and available identifiers. The search also accepts a DOI or arXiv identifier.

`remile surf download --query arXiv:2508.14085 --folder /absolute/existing-folder` verifies and saves a PDF using the same lookup as the Surf tray. Select a DOI or arXiv identifier from the search results. If you enabled [OpenAlex downloads](workspace-layout.md#find-papers-with-surf), the CLI can use the saved key and incur charges. When a browser route is available instead, the command returns its URL and exits with status 1. Access depends on the publisher and your institution's subscription.

## Reference library

`reference libraries` lists stable library/collection identities and parent IDs. `reference list [--library UUID] [--query text] [--limit 1..200] [--offset N] [--trash]` returns bounded bibliographic metadata with stable record IDs and revisions. `reference show --id UUID` returns fields, attachment paths and BibTeX. `reference export [--library UUID] [--id UUID] [--output /absolute/new.bib]` exports active records across all libraries unless scoped. Citation keys must be unique in the exported set. The output file must be new. These commands use the shared local catalogue without a running editor or model request. See [Reference](reference.md) for the native workspace and fixed citation-key formats.

In Reference, right-click a library or collection and choose **Copy library ID** or **Copy collection ID**. Pass that UUID to `--library`.

Reference writes use the same transaction service as the native workspace:

| Command | Result |
| --- | --- |
| `reference collect --library UUID --source-file /path/document.pdf` | Save a PDF using local metadata and the same duplicate checks as Search |
| `reference import --library UUID --source-file /path/records.bib` | Import BibTeX or a PDF into an explicit library or collection |
| `reference import-review [--library UUID] [--limit N] [--offset N]` | List PDF imports with missing metadata or possible duplicates, with revision tokens |
| `reference keep-import --id UUID --expected-revision UUID` | Keep the current metadata or leave a possible duplicate separate |
| `reference merge-import --id UUID --expected-revision UUID --into UUID --expected-base-revision UUID` | Merge an import into the chosen duplicate, keeping its citation key and both records’ PDFs |
| `reference recognise --id UUID --expected-revision UUID` | Fill missing metadata by DOI, arXiv ID, ISBN or title through the running app. Preserves existing fields |
| `reference update --id UUID --expected-revision UUID --source-file /path/record.bib` | Replace metadata from one BibTeX entry, preserving the citation key and an omitted abstract |
| `reference attach --id UUID --expected-revision UUID --source-file /path/paper.pdf` | Attach a managed PDF |
| `reference detach --id UUID --expected-revision UUID --attachment UUID` | Remove an attachment link. Shared bytes remain until unused-file cleanup |
| `reference trash --id UUID --expected-revision UUID` | Move the record to Reference Trash |
| `reference restore --id UUID --expected-revision UUID` | Restore the record |
| `reference regenerate-key --id UUID --expected-revision UUID` | Apply the current citation-key rule unless the key is locked |

Read `show` immediately before a mutation and supply its revision. A stale revision fails without applying the change. The native workspace reloads external catalogue changes through directory events. Permanent deletion, library creation, merge and network lookup remain native actions. If a write is interrupted, inspect the catalogue before retrying. Import is not idempotent.

## Overleaf projects

Download the project in remile, then use **Copy project ID** in the Overleaf library or Recent documents. The same ID works on any Mac with a downloaded copy.

```sh
remile overleaf list --query "remile-sample-4"
remile overleaf show --id overleaf:PROJECT_ID
remile overleaf read --id overleaf:PROJECT_ID --file main.tex
remile overleaf open --id overleaf:PROJECT_ID --show
remile overleaf review --id overleaf:PROJECT_ID --format json
remile overleaf review --id overleaf:PROJECT_ID --format markdown --output /absolute/new-review.md
remile overleaf review --id overleaf:PROJECT_ID --format bundle --output /absolute/new-review.zip
```

Replace `PROJECT_ID` with the copied 24-character ID. `list` returns project names, persistent IDs, connection UUIDs and local roots for copies on this Mac. Several account connections to the same project require `--connection UUID`. Several open windows require `--target UUID` from `documents`.

`show` returns known sync status and the last recorded sync time. For an open project, `online` reports the transport (`git` or `none`), connection state, pending document count, review status and latest confirmation time. `online.confirmed` becomes false as soon as local typing is pending. The original `live` field remains an identical compatibility alias. A closed project returns both fields as `null`. For an open project it also returns the session target, source hashes, unsaved state and whether its PDF matches the current source. For a closed project, PDF currency is unknown. `read` returns an open editor buffer or the saved UTF-8 source, its SHA-256 and origin. It accepts project-relative text paths up to 4 MB and refuses paths outside the project. Unsaved buffers take precedence over disk files.

From 0.2.4, enable the review connection in the app before using `review`. The CLI cannot enable it.

`online.lastGitTransfers` lists the fetch, push and confirmation steps from the latest sync attempt, with elapsed milliseconds, success and any reported HTTP error code. The entries omit Git command output and credentials.

Files imported through the editor keep their project-relative paths. Use `read --file contents/section.tex` for editable sources or `inspect /absolute/project` to list files on disk, including images. The editor handles completion and folder drops.

`review` reads the connected account's current server comments and tracked changes directly. It does not require opening the sidebar first. JSON is the default. Markdown carries project, document, thread and change identities, UTF-16 anchors, source hashes and bounded source excerpts. `complete: false` identifies missing or changing review locations. Read-only review access never accepts, rejects, resolves or edits a record.

A review bundle contains `review.md`, `review.json`, text sources and a hash manifest. Editor buffers take precedence over saved files. A differing review snapshot is retained under `review-source/`. Figures, compiled PDFs and account credentials are omitted. Use new absolute output paths. Export is bounded to 1,000 text sources and 64 MB, including differing review sources.

Listing, showing and reading do not fetch remote changes. `remoteFreshness: not-checked` means these results cannot establish the latest Overleaf version. `observedAt` records local observation time. Read again after edits, and retain source hashes with review findings.

`overleaf open` reuses a unique open session. Add `--show` to open a closed project in the editor and compile its preview. It refuses to replace unsaved work. Use the returned target with `read`, `pdf-read`, `logs` and other live commands. To work on a closed project without switching the workspace, use `read --id` to inspect its saved source or `build` with its local path to compile it. Research folders are supplied separately in the agent request.

## Open editor

Run `documents` to discover open document sessions, then pass `--target UUID` to a live document command. `status` also returns this identity. The editor and a document opened from Search, Reference or Shelter have separate targets, even in the same window. Commands without a target use the foreground document when one is open. Reopening a document creates a new target. Check the target status and buffer fingerprint before applying edits. Opening a document or extension in the app requires `--show`.

For a saved local LaTeX project or Markdown file, right-click its recent item and copy its ID. `remile resolve --id local:UUID` returns its path and kind while the app is closed. With remile running, `remile open --id local:UUID --show` opens it. IDs are stored on this Mac. Copy the ID again before moving or renaming a file that an editor has replaced during saving to refresh its bookmark. For buffer edits, get the current `--target` from `documents` after opening.

### Organise an open LaTeX or Overleaf project

```sh
remile mkdir --folder figures --target TARGET_UUID
remile add-files /absolute/plot.pdf --into figures --target TARGET_UUID
remile files --folder figures --query plot --limit 10 --target TARGET_UUID
remile move --file draft.tex --file old-figure.pdf --into Archive --target TARGET_UUID --dry-run
remile trash --file Archive/old-figure.pdf --target TARGET_UUID --dry-run
```

Use `files` to refresh the sidebar. A query, folder or limit returns just a page of matching paths, with `nextOffset` when more results are available. Use `--to NEW_PATH` to move or rename one item, or repeat `--file` with `--into FOLDER` to move several into an existing folder. Use `--into .` for the project root. `add-files` copies up to 20 files or folders without replacing existing names. Trash moves items to the macOS Trash. Changes in connected projects can sync to Overleaf. Update any affected LaTeX references after a move.

### Organise a saved LaTeX project

```sh
remile files --project /absolute/manuscript --query methods --limit 10
remile mkdir --project /absolute/manuscript --folder figures
remile add-files /absolute/plot.pdf --project /absolute/manuscript --into figures --dry-run
remile create-file --project /absolute/manuscript --file methods.tex --text "% Methods"
remile move --project /absolute/manuscript --file old.tex --to archive.tex --dry-run
remile trash --project /absolute/manuscript --file archive.tex --dry-run
```

`--project` takes an absolute directory and works with remile closed. Omit `--dry-run` to apply the operation. For `add-files`, the preview checks the top-level input paths and destination names. Listing returns 30 paths per page by default and includes folders. If the project is already open, commands use that editor and return its target. Open a connected Overleaf project before changing its file tree so that remile can track the changes for sync.

| Command | Result |
| --- | --- |
| `open /path/document --show` or `open --id local:UUID --show` | Open a document or project |
| `resolve --id local:UUID` | Find the current path of a saved local document |
| `files [--folder FOLDER] [--query TEXT] [--limit N] [--offset N] [--target UUID]` | List or filter the open project's files and folders |
| `move --file PATH --to NEW_PATH` or `move --file PATH [--file PATH ...] --into FOLDER` | Move project items and update the selected file path. Use `--dry-run` to preview |
| `trash --file PATH [--file PATH ...] [--dry-run]` | Move project items to the macOS Trash |
| `mkdir --folder FOLDER` | Create a folder in the open project |
| `add-files /absolute/input [/absolute/more ...] [--into FOLDER]` | Copy files or folders into the open project |
| `documents` | List open document session identities, paths, kinds and unsaved state |
| `status [--target UUID]` | Read document state and compile counts |
| `writer-view [--zoom 0.25..2\|--fit] [--rulers on\|off] [--target UUID]` | Read or change the open Writer viewport without editing its contents |
| `writer-page [--columns 1\|2] [--header TEXT] [--footer TEXT] [--top-line on\|off] [--bottom-line on\|off] [--page-numbers on\|off]` | Read page layout or change it with `--expected-sha256 HASH`. Use `--clear-header` or `--clear-footer` to remove text |
| `writer-object --id UUID [--wrap on\|off] [--lock on\|off]` | Read object layout or change it with `--expected-sha256 HASH` |
| `diagnostics` | Read main-process memory, source size, cached hashes, build-cache ownership and automation transport |
| `library-search "question or keywords" [--no-boost] [--offset N] [--limit N]` | Search the current local library with the same engine and boosting policy as the app. Use `--limit 1..200` to cap ranked excerpts and `nextOffset` to continue. The default is 200 |
| `pdf-read [/path/document.pdf] [--page N] [--find text] [--render /path/new.png]` | Read PDF page text, annotation data and search bounds. Optionally render a page image |
| `read [--file relative.tex] [--start-line N \| --find TEXT] [--lines N]` | Read all or part of the buffer with its revision and edit range |
| `edit (--find TEXT \| --start UTF16 [--length UTF16]) --replace TEXT --expected-sha256 HASH [--dry-run]` | Apply or preview a checked edit to the current source |
| `replace --source-file /path/source --expected-sha256 HASH [--file relative.tex]` | Apply an undoable whole-buffer edit |
| `create-file --file relative.tex [--text TEXT \| --source-file /path/source]` | Create a source in an existing project folder |
| `create-file /path/new.md` or `create-file /path/new.docx` | Create a local file with optional initial text |
| `new-project /path/new-project` | Create a new LaTeX project with the standard `main.tex` template |
| `save [--output /path/new-project]` | Save the current document. New LaTeX drafts require a new project directory in `--output` |
| `export --kind pdf --output /path/new.pdf` | Export PDF |
| `export --kind source --output /path/new.md` | Export the Markdown buffer |
| `export --kind source --output /path/new.zip` | Export a LaTeX project snapshot |
| `logs [--tail characters]` | Read compiler output and structured diagnostics |
| `compile [--scratch] [--submission-check] [--wait]` | Start a build or wait for its current PDF and diagnostics |
| `submission-compare` | Check current and embedded sources with pdfLaTeX |
| `submission-compare --anonymous` | Also check successful builds for author metadata, first-page email addresses and visible LaTeX author names |
| `submission-compare --status` | Read both results, progress, logs and captured source hashes |
| `comments [--format markdown\|json] [--output /path/comments.json]` | Read or export current PDF comments, including unsaved notes |
| `review [--run\|--stop\|--clear] [--file relative.tex]` | Start a manuscript review, read saved questions, stop pending work or clear results |
| `review --criteria` | Read the bundled review criteria and question instructions |
| `review [/path/project] [--format markdown\|json] [--output /path/new-questions.md]` | Read or export saved manuscript questions and source evidence |
| `history` | Read project checkpoints and tool markers |
| `select --file relative.tex` | Show a source file in the editor |
| `rename --file relative.tex --name NEW` | Rename a project file |
| `rename --kind project --name NEW` | Rename the project |

Markdown supports read, replace, save and export. Source replacement preserves the current view and supports Undo. Save is explicit. The eye control shows tracked edits in Markdown, LaTeX and Overleaf. Saving the source also saves the marks on this Mac. When a file changes elsewhere, remile restores marks where it can match unchanged text uniquely.

[Manuscript review](manuscript-review.md) returns questions linked to captured source versions. Starting, stopping and clearing require the running app. Starting also requires the target LaTeX project to be open. `--run` returns immediately, so read `review` again for progress and results. An explicit project directory supports offline reading and export of saved results.

## Rendered LaTeX text and editable exports

```bash
remile read --format text --target UUID
remile read /absolute/project --format text --main manuscript.tex --file sections/methods.tex
remile export /absolute/main.tex --kind docx --pages 2-4,7 --output /absolute/methods.docx
remile export /absolute/manuscript.pdf --kind markdown --pages 3 --output /absolute/page.md
```

The open LaTeX or Overleaf project uses its current compiled PDF. An input project or TeX file on disk is compiled locally in a temporary directory. When `--file` points to an included chapter, remile compiles it with the main file's preamble. Page numbers are one-based PDF positions in the chosen render. Use `read --file` for the editable TeX source.

Word and Markdown contain editable text extracted from the rendered pages. PDF layout, figures, tables and equation structure are outside this export. The text follows the PDF's reading order and printed macro expansion.

## Source tools

`transform --action strip-notes|embed-bibliography|restore-bibliography|toggle-comment|indent|outdent --file relative.tex` returns a proposal and its source fingerprint. Add `--apply --expected-sha256 HASH` to apply it without changing the selected file. Restore requires the original `.bib` files and an intact block embedded by remile with recovery markers. Comment and indentation actions accept UTF-16 `--start` and `--length` offsets.

Bibliography embedding prepares classic BibTeX output. Submission comparison runs local pdfLaTeX on the current and hypothetical embedded sources in separate snapshots. It returns a log for each result and reports source changes during the check as `sourceChanged`.

## Transport

The application processes fixed requests through `~/Library/Application Support/local.remile.app/Automation`. Directory events wake the server when files change. It does not poll while idle. Owner-only request and response files use UUID names. The CLI writes a request, reads its response and removes both files. Edits require the current source fingerprint. Exports require a new output path.

A timeout does not confirm whether an operation ran. Inspect the current state before retrying a write. Queued writes do not yet expose operation expiry or recoverable operation IDs. Use an explicit session target for document edits. Offline path commands and global library search do not use session targets. For PDF reads, comments and reviews, choose a path or a target rather than combining them.

`diagnostics` reads the active workspace without editing it or generating AI requests. Memory values describe the main process and exclude WebKit helper processes and system model services. Active build folders are ownership counts, not an on-disk size measurement. Use matched documents and window states when comparing runs.

Comment exports contain the document filename rather than its local path. JSON includes a schema version, stable annotation identifiers, page, author, text, optional highlight quote, modification time and reply parent. File exports require a new `.md` or `.json` path.

For a connected Overleaf project, `comments` exports the latest snapshot from its native Comments view. Account credentials remain inside the app.

## PDF page context

`pdf-read /absolute/document.pdf --page 18 --find "Linear" --render /absolute/new.png` works without opening an editor. Page numbers start at one. The JSON response includes page count, label, bounded text, annotation types/text/rectangles and search rectangles in PDF page points with a bottom-left origin. The optional image uses a new PNG path and a maximum thumbnail dimension of 1600 points. Locked PDFs and copying restrictions are honoured.

Without a document path, `pdf-read` reads the current reader page, including unsaved annotation edits, and reports whether the document has unsaved changes. Text is capped at 64,000 characters, annotations at 500 and matches at 100 per page. The response flags truncated text. This command reads context without editing the PDF or changing its visible page.

Start the app before using library search. Keywords use the local index. Questions can use optional Apple Intelligence refinement. `--no-boost` and Manual keep it off. The response reports `engine` (`B0` for local ranking or `B-guided` after refinement), `expansionPhrases` and `searchScope`.

Each response contains up to 200 matches. Pass the returned `nextOffset` as `--offset N` to continue while `hasMore` is true. Keep the query and library unchanged while paging. CLI search does not change the editor’s search field or document selection.


Reference list summaries include publication/type and a summaryTruncated flag. Lists and suggestions retain separate `authors` and `editors` fields, with `contributors` for display and `contributorRole` identifying the fallback used. Sorting by `author` uses editors when no author is recorded. Title is limited to 1,000 characters, authors/publication to 500 and year to 32. Use show with an explicit ID for the complete stored fields. Each response reads records and library identities from one catalogue snapshot.

`REMILE_CHECK_PYTHON=/path/to/python3.12 zsh tools/check_automation_targets.sh /absolute/external/check-directory` runs isolated ZIP and multi-document targeting checks. Fixtures cover retained assets, unsafe paths, existing destinations, nested Finder archives and unfinished LaTeX source. No user document or account is used.

### Citation payloads

`remile reference citation --id UUID --kind latex` returns a citation, BibTeX entry and reference revision without changing files. Use `--kind markdown` for `[@key]` syntax. Discover IDs through `reference list`. An agent can inspect the destination bibliography with `read`, then use the existing hash-checked `replace` workflow to append the entry. Check existing keys before writing and preserve the original source. No citation command deletes entries or automatically changes bibliography configuration.

`remile reference suggest --library UUID --query text --limit 8` uses the editor's citation matcher. Search keys, titles, authors and stored abstracts. Add `--context "sentence before the citation"` to rank by local topic overlap. Use `--libraries UUID,UUID` instead of `--library UUID` to search several libraries or collections together. This read-only command uses that selection, without an active editor or project bibliography. Context is limited to 1,200 UTF-16 units.

Suggestions include the reference ID, revision, citation key, title, contributors and year. Pass a returned ID to `reference citation` for the citation and BibTeX payload. Suggestions never modify the library or manuscript.

### Read a reference source

Use `reference show --id UUID` to discover attachment IDs. Then run `remile reference evidence --id UUID --attachment UUID --page 1` to read one verified PDF page. The response includes the reference revision, attachment ID, SHA-256, PDF page position and bounded extracted text. Missing, changed or restricted files fail explicitly. This command is read-only and makes no AI request. Agents can pass the returned evidence to their own reasoning workflow. The in-app Ask panel uses the same attachment identity checks before retrieving source passages.


### Save and read source passages

`remile reference passages --id UUID` returns saved passages, their provenance and whether each original attachment is still listed with the same hash. This flag checks catalogue metadata, not the current file bytes. Read `reference evidence` to verify the PDF bytes before using its text.

`remile reference save-passage --id UUID --attachment UUID --expected-sha256 HASH --page 1 --start 0 --length 120` saves text extracted from that verified PDF range. The hash comes from `reference show` or `reference evidence`. Start and length are UTF-16 offsets in the full PDF page text. The command rejects an outdated hash, invalid range, copying restrictions and selections over 4,000 units. It never accepts replacement quote text. The native viewer uses the same writer. The result includes a stable passage ID and can be exported by saving the JSON response. Repeated saves of the same PDF range reuse that ID. These commands make no AI request or manuscript edit.


`diagnostics` includes decorative update ticks and whether the app has an active key window. Compare tick differences over a measured interval. Paused or hidden artwork should add no ticks. These fields describe presentation activity, not GPU usage or a whole-app performance score.

## PDF images and tables

Use `pdf-regions /absolute/paper.pdf --page 4` to list embedded image regions. Add `--tables` to recognise tables on that page on this Mac (macOS 26 or later). Table results include `needsReview: true`. Check values against `pdf-read` and the original page.

Export a region with `--region image-1 --output /absolute/new.png --expected-sha256 HASH`. Use the hash returned by inspection. Tables require `--tables` and a `.tsv` or `.md` output. Existing files are never overwritten. Region bounds use PDF page points before rotation, with a bottom-left origin. Images are page-region renders up to 2,200 pixels on the longest edge.

Reference CLI import and collect keep their local-only behaviour. Use `reference recognise` afterwards for explicit online enrichment. `status` reports whether the active LaTeX project is a draft.
