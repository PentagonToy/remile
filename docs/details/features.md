# Features

## Documents and windows

Home opens PDFs, Markdown files and LaTeX projects. Recent documents show their format. **Continue** reopens the most recent item. A leaf badge identifies Overleaf projects. Right-click an entry to reveal its file or remove it from Recent. Open **Convert to PDF** to add PDFs, images, Word and Markdown in one queue. Drag to arrange the files. Choose the single-document icon above the preview for one PDF, or the stacked-document icon for separate PDFs. Review the result before saving. Choose **Compress…** from the single-PDF preview to review its size and save a compressed copy. **Combine files** also joins Markdown files into one Markdown document.

Files opened from Finder, Mail or **File → Open…** keep the project you are editing open. An already open file uses its existing window. Other PDFs join an open reader or open in a new reading window. Other documents use an empty Home window or a separate window. **File → New Window** (⇧⌘N) also opens an independent workspace.

Named Markdown files and local LaTeX projects save as you edit. **Save** (⌘S) writes the active document immediately. If the file changes on disk, remile. keeps your edits open and reports the save failure. Closing a document or quitting checks unsaved changes. Overleaf manages local saves and online sync. Settings and appearance preferences are shared.

Navigation sidebars share a responsive starting width across Home, Search, PDF, Markdown, LaTeX and the Overleaf library. Drag a grip to adjust a panel. Narrow windows prioritise the document. LaTeX retains its centred initial source/PDF boundary.

Choose **Help → Take the tour** or open the User guide. Settings lists each workspace in its sidebar. **Appearance** controls the interface style, animation and updates. Reduce Motion suppresses added motion. Decorative motion stops when its window loses focus or its view closes. See [installation and updates](../distribution.md).

## PDF

Use the page field, single/two-page layout or page overview to navigate. The sidebar contains pages, outline, search, highlights and comments. Scan & OCR recognises text with Apple Vision.

Edit PDF provides notes, highlights, freehand drawing, rectangles, ellipses and page controls. A text highlight uses one annotation per page, including selections across inline maths. In page overview, the contextual toolbar offers PDF addition, paper size and rotation of selected pages. Paper size applies to all pages. Drag thumbnails to rearrange pages, or right-click to delete selected pages. Undo restores deleted pages. Drawing and annotation tools appear in the reading view.

Choose **Reply** beneath a note to add to that thread. Save writes edits to the open file. Undo restores edits and deleted highlights or comment threads. Export comments as Markdown or JSON from the Comments heading, including authors and replies. Search previews use the same Save/Discard flow for highlights.

Signed PDFs start with an editing lock. Click it and accept the warning to edit. Blocked actions shake the lock. Supported, permitted annotation saves preserve the original signed bytes through an incremental update. Page changes and unsupported formats can affect signatures. The save checks cover content integrity and supported PDF signature permissions, not certificate trust, expiry or revocation. One temporary original is retained during the editing transaction and removed after Save or Discard. Form data must survive an annotation rewrite.

## Markdown

Read, Edit and Split share one source buffer. Split initially gives the source and preview equal space. Format supports styles, links, lists, maths, code and tables. Spreadsheet paste creates a table. Paste as Markdown preserves formatted text. Share exports PDF.

Reading previews load remote images near the viewport, with up to three requests, a 12 MiB per-preview memory cache and a shared 256 MiB HTTP disk cache. New previews can reuse cached responses. Refresh and no-store rules follow the source's HTTP cache policy. Cookies and saved credentials are excluded. Going offline cancels requests without deleting the cache. Offline or unavailable images show labelled placeholders. Unsupported formulae show their original TeX while the surrounding text remains readable.

Local raster images and passive SVGs appear in previews and PDF exports. Keep assets in the document folder or its subfolders. HTML `<img>` and `<picture>` are supported. Theme variants follow the reader appearance and PDF export uses the light fallback. PDF export requires local images and supported formulae. Scripts and embedded content are excluded.

Markdown settings control line numbers, source size, spelling and live preview. TeX completion offers commands and environment blocks. Tab accepts a candidate. Escape dismisses it. See [writing assistance](../assistant.md) for proofreading and native spelling corrections.

## LaTeX

Choose LaTeX on Home to open an untitled draft. Save asks for a project folder. Unchanged drafts close without a save question. Drop a source folder or ZIP onto the card to open an existing project. Choose a parent folder before extraction. remile. creates a new project folder, preserves assets and leaves the ZIP unchanged. Save writes to the extracted project. Source export creates a new ZIP. Unfinished source remains editable when compilation fails.

Open a project folder, choose its main document and compile with a local TeX installation. LaTeX settings select the engine, binary directory, editor theme and history interval. Settings → LaTeX sets a shared compilation limit of 90, 180, 300 or 600 seconds. The default is 180 seconds.

The project navigator has three views. **Files** shows folders on disk. **Groups** groups files while keeping their source paths. **Outline** shows headings for the open file. In the main document it follows literal input, include and subfile links across the project. Click a file or press Return on a selected file to open it. Filter by name or path, and use Cmd or Shift to select multiple files.

[Continue on another Mac](../workspace/latex.md#continue-on-another-mac) with the same project settings and active source file. Open **Groups** to refresh the arrangement. Each Mac saves its own revision, including an empty list when you remove the last group. No group files are added to the manuscript or sent to Overleaf.

The + menu creates files, folders and collections. New and imported files can use any extension. Use **Rename** in the context menu to edit the item in its row, or double-click the project title to rename the project. The file menu also offers **Copy path**, **Download…**, **Duplicate**, **Move to collection** and **Move to Trash**. Choose **Set as main document** on another TeX file to change the file remile compiles.

The bounded title box centres names that fit and keeps the beginning of long names visible. Selecting a PDF, EPS or image asset opens a preview beside the compiled document. EPS previews and pdfLaTeX conversion require `epstopdf` and supporting tools. SyncTeX links source and PDF locations. Cmd+/ toggles comments. Tab and Shift+Tab adjust indentation.

A green check beside Compile means the PDF matches the current source. Errors opens diagnostics and dependency guidance. Settings → LaTeX → Check LaTeX Environment checks tools and declared packages without compiling or installing. Installation commands are provided for review. Successful compilation verifies the dependencies used by the project.

Compile options includes a fresh rebuild and submission comparison. The comparison builds the current source and a bibliography-embedded variant in separate snapshots. Writing tools offers reviewed bibliography embedding and author-note removal. History keeps checkpoints at the selected interval. The Recent menu can move local editing history to Trash.

## Overleaf

Browse account projects in a grid or list. The library shows availability on each card and keeps local labels and manual order for downloaded projects. Open a cloud project to download its files. See the [Overleaf guide](../workspace/overleaf.md) for account setup and disk cleanup.

An internet connection is required to open projects from the Overleaf library. remile reuses cached files where possible. Changes sync through Git and compile on your Mac. Independent edits merge automatically. If text overlaps, remile keeps the Overleaf text and saves your draft on this Mac. See [synchronisation](../overleaf-realtime.md).

Review comments and suggestions use a separate web-session connection. When you reject a suggestion, remile uses the active sync mode to restore and verify the source before clearing the suggestion. Git updates can move or remove review markers.

## Library search

Add PDF or Markdown folders to Library, then press Return to search. Use the Library or folder’s **…** menu to update its index. The folder menu also offers **Rebuild Index**. Choose **Index Status** to see failed files and pages without searchable text.

Keyword results appear first. Optional Apple Intelligence refinement follows for questions. Offline and Manual modes keep search local. Use quotation marks for an exact phrase.

| Control | Use it to |
| --- | --- |
| Relevance | Group matching passages by document. |
| Rank | Read matches in relevance order. |
| Page arrows | Browse beyond the current 200 results. |
| Search filters | Choose a folder, filename or format, or require every query word. |
| [Find evidence](../workspace/search.md#find-evidence-for-a-sentence) | Check a sentence against excerpts from your library with ChatGPT or GitHub Copilot. Open a match to read the original passage. |
| Include bibliography matches | Search detected reference lists as well as the main text. |

Search filters apply before ranking and paging. The sort control changes the display of the current results page. Identical passages may be grouped, so a page can contain fewer than 200 matches. PDF preview and Ask stay beside the result. Narrow windows use Results and Preview tabs.

Search recognises scientific spellings such as `H₂` / `H2` and `ε` / `epsilon`. Repeated PDF margins do not raise a page's relevance. Bibliography detection is conservative. Uncertain sections remain searchable, and exact phrases split across PDF line breaks may still be missed. Original documents are unchanged.

[Search guide](../workspace/search.md) · [Local automation](../cli.md#common-workflows)

## AI and local tools

Apple Intelligence, ChatGPT and Manual share one provider selector. Ask works with PDFs, Markdown, LaTeX projects and search results. Proofreading and LaTeX suggestions present changes for review and support Undo. The eye control shows edits applied through the remile CLI. See [AI and writing](../assistant.md) for connections, context and privacy, and [CLI](../cli.md) for local automation.

Compilation uses temporary copies, which are cleared automatically when no longer needed. Editing history, search indexes, project copies and drafts are kept separately.


The LaTeX and Overleaf build-log button stays visible in narrow windows. A dot above the terminal is red for errors or a failed build and yellow for warnings alone. Clean builds show the terminal without a dot. During compilation, the dot waits for the new result.
