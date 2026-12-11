# Reference

Reference keeps citations and PDFs together. Open it from Home. Libraries and collections sit on the left, records in the middle, and metadata and a PDF preview on the right.

Right-click a reference and choose **Reveal in Finder** to locate its attached PDF. For multiple attachments, choose a file from the submenu.

## Add and organise

Use Add to import PDF or BibTeX files, enter details or find a paper. Drop files into Harbour to import them into the selected library. Drop a PDF on a record or its preview to attach it to that record. Imports copy PDFs into managed storage and retain the originals.

On import, remile reads the ordered author list from the PDF's XMP metadata when available. If the document title is missing or looks like a journal masthead or publisher production code, remile checks the XMP title and then the first page. The PDF is saved locally before background lookup begins.

For an existing entry with one author, **Update metadata…** can recover the rest of the list when the attachment matches the reference and its first author matches the stored name.

### Metadata lookup

| Action | Source | How changes are applied |
| --- | --- | --- |
| **Automatic PDF import lookup** | A detected DOI or arXiv ID in an imported PDF that needs metadata. | Check the identifier and apply the citation-key rule to a new reference after filling its fields. Keep an existing reference's key. |
| **Update metadata…** | Attached PDFs, then online lookup by DOI, arXiv ID, ISBN or title. | Review the changes for one or more selected references, then apply the checked rows together. |

**Update metadata…** reads attached PDFs when offline. Online, remile sends the identifier or title to the lookup service to fill missing fields and abstracts. PDF files stay on this Mac.

For books, remile checks the first three PDF pages for an ISBN. It checks valid ISBNs against Open Library and can also look them up in Crossref. If the ISBN is missing or unreadable, a matching printed title, contributors and edition can identify a book in Open Library. Ambiguous editions are left for review.

When the DOI matches, **Update metadata…** also shows proposed corrections to existing titles, contributors and publication details. These proposals open unchecked. Select the rows you want to apply.

When a PDF has a recognisable repository cover, remile checks the following pages for the article title and journal DOI. It also checks the article’s first-page footer when the cover and article titles agree. Search indexes the article under its title and keeps the original PDF page numbers.

arXiv uses the original submission date for the preprint year and retains the requested version ID. Published journal or conference details are not replaced with a preprint's publication fields.

Crossref and arXiv abstracts are saved with the reference. When Crossref has none, remile can try an identifier-matched OpenAlex record and reconstruct its abstract from the [word-position index](https://help.openalex.org/data/works/attributes/#abstract_inverted_index). The response and reconstructed text have fixed size limits. An unavailable abstract keeps the other recognised fields. Existing abstracts are preserved. No PDF text is uploaded.

**Include abstract** in Reference settings controls BibTeX copying, export and insertion. Turning it off keeps the library's abstract available to local suggestions without adding it to the manuscript bibliography.

To find a PDF for an existing record, right-click it and choose **PDF → Find a paper…**. remile checks PDFs already open or attached, then looks for a public copy. **Attach PDF** keeps the confirmed file with the existing record and citation key.

| Available details | Where remile looks |
| --- | --- |
| arXiv ID or arXiv DOI | The public archive, keeping any specified revision |
| PMCID | The public PMC article PDF route |
| DOI or source URL | The source page's PDF metadata or PDF alternate links |
| DOI after other routes fail | OpenAlex public repository and publisher locations |
| Title only | One exact Crossref match, then its public sources |

An advertised PDF link may return a sign-in page, another paper or a chapter. remile checks that the file is readable. It also compares the extracted identifier or title when attaching to an existing reference or when the article page declares a DOI. Whole books need a matching book title. **Choose PDF…** lets you select a downloaded copy for the same checks.

Each public PDF search tries up to eight candidate URLs within 90 seconds. The file limit is 25 MiB. **Cancel** stops the lookup.

### PDF access

Paste a public HTTPS article, PDF or web page link into **Find a paper…**. For a web page, remile reads the title and any author, organisation and date supplied by the site. **Add Web Page** saves those details, the URL and the access date as an `@online` entry. Signed PDF links are used only for downloading.

For a ScienceDirect link, remile looks up the article in Crossref and checks for a matching local PDF. If it needs the publisher’s copy, it opens the article in the same window. Sign in if asked, then use **View PDF** on the publisher’s page. To reuse your session across ScienceDirect journals, choose **More actions → Remember sign-in on this Mac** before signing in. **Forget sign-in** clears the saved session. The publisher or institution may require you to sign in again.

If the publisher page cannot open in remile, choose **More actions → Open in browser**. After downloading the file, return to **Find a paper…** and choose **Choose PDF…**. If you only need the paper’s citation, choose **Add without PDF**.

### Libraries and selection

Right-click empty space in the sidebar to add a library, or right-click a library to add a collection. **Move to collection** keeps the record’s identity. **Copy to library** creates an independent record and reuses the attached PDF data.

Command-click selects several rows and Shift-click selects a range. Row context menus offer editing, BibTeX copying/export, attachments and Trash. Delete retains the record and attachments in Trash. Restore returns them. Empty Trash permanently removes discarded records and unshared files after confirmation.

## Columns and keys

Title, Author / Editor, Journal / Publisher, Year and Type are visible by default. Click a heading to sort ascending, then again to reverse. Text uses natural alphabetical order and years use numeric order. Empty values stay last. Drag a heading's right edge to resize it. Widths and visible columns are remembered and included in presets. Title stays visible and starts widest.

Columns share the available space. Saved widths return when the pane is wide enough. On smaller panes, columns shrink to readable minimums before horizontal scrolling is needed. Double-click a column boundary to return that column to automatic sizing. Reference settings → Reset widths restores automatic sizing for every column.

Settings below the sidebar artwork controls columns, citation keys and abstract export. Keys use the first author's surname, or the first editor's surname when no author is recorded, followed by the year and one or two title words. Missing contributors use `Reference`, missing years use `nd`, and collisions receive numeric suffixes. Changing the rule affects new records. Regenerating stored keys can require changes to manuscript citations.

Edited volumes may have editors rather than a single author. Author / Editor shows the editor with `(ed.)` or `(eds.)` when no author is recorded. The metadata inspector and BibTeX export keep the two roles separate. An edited book's empty author field is not necessarily missing information.

Existing keys remain unchanged when metadata is enriched. Use **Regenerate key** in the inspector when it suggests a replacement for an older placeholder, or **Regenerate citation key** from the context menu. Update manuscript citations that use the old key.

Double-click a metadata value or citation key to edit it. Click Type to choose a reference type. Return saves and Escape cancels. Stored abstracts appear last, below the dates, in an Abstract section that starts collapsed. Expand it to read or copy the text. Use Edit reference to change the abstract. BibTeX exports omit abstracts unless enabled in Reference settings. Uncommon imported types and fields remain stored.

## Review and Undo

Clean up reviews local metadata proposals and duplicate candidates. Merge selected is available for related records. Review the base record and conflicting fields before merging. Distinct PDFs are retained and extra records are removed without going to Trash. Manuscript citations are not rewritten.

Undo and Redo retain up to 30 session changes within an 8 MB metadata limit. PDF bytes are not copied into Undo. External catalogue changes clear incompatible history. Empty Trash clears Undo.

## Complete a library

Clean up library has Metadata and Duplicates views. Opening it makes no online lookup. **Look up missing** checks records with incomplete metadata or a recognised placeholder title, with up to three requests in progress. Provider pacing still applies. Stop cancels pending requests and keeps completed proposals for review. **Apply selected** writes only checked changes with revision checks and Undo.

Add PDFs through Add PDF or by dropping them onto a reference. Clean up does not manage missing attachments.

## Storage and other Macs

In **Settings → Storage**, the remile folder contains the Reference catalogue and managed PDFs alongside the other storage data. **Move Storage…** verifies the copy before switching on the next launch. Previous files remain available.

Reference keeps attachment paths relative to the library. Search indexes stay on each Mac. Each Mac contributes its own Overleaf edit marks and project list. Project checkouts and credentials stay local. Machine identity and storage paths are excluded from presets.

If copying fails, the active location is unchanged. If the selected drive is missing, reconnect it. Keep cloud files downloaded before opening storage. This uses a local folder or mounted drive, rather than a remote database service.

Turn off **Allow Reference edits** in **Settings → Storage** to keep a Mac read only. You can still save PDF copies outside the library. Edit on one Mac at a time and wait for changes to finish syncing before switching Macs. Cloud conflicts need manual review. Keep unresolved conflict files until they have been reviewed.

Keep the library downloaded on every Mac that needs offline access. Apple documents [Keep Downloaded](https://support.apple.com/en-gb/guide/mac-help/mchl1a02d711/mac). Dropbox describes [conflicted copies](https://help.dropbox.com/organize/conflicted-copy) caused by concurrent or offline edits. Shared-folder behaviour is tested with local copies at different paths. Two physical Macs and provider conflict recovery require separate validation.

## Presets

Settings → Storage → Presets offers Save preset and Load preset. A versioned JSON file carries appearance, editor, search, citation-key, column and pane-width preferences. Save separate files for different working environments, or put a preset in Dropbox or iCloud Drive and load it on another Mac. Existing remile settings JSON exports remain compatible.

Loading requires confirmation. Accounts, credentials, network permissions, documents, library paths and read-only access mode stay local. A preset restores the supported preferences it contains. It does not synchronise itself automatically or transfer library data. Reopen a workspace to apply saved pane widths.

## Cite while writing

The book button in LaTeX, Overleaf, Markdown and Search opens the reference picker. **Use for citations** has checkboxes for one or more libraries and collections. These choices are remembered for the current document and used by TeX completion too. Uncheck every library to use only the project bibliography. A reference in both a selected library and collection appears once. Copy citation returns `\cite{key}` for TeX or `[@key]` for Markdown. Markdown rendering depends on the export tool.

In TeX, type `\cite{` to search keys, titles, authors, years and stored abstracts. Without a useful sentence context, project bibliography entries appear before library entries. With context, related sources can appear first. Explicit key prefixes retain priority. Arrow keys select a suggestion, Return or Tab inserts the key, and Escape dismisses. No AI request or PDF analysis runs while typing.

See [Read citation hints](../reference.md#read-citation-hints) for the meaning of Topic match, Limited overlap, No clear match and the source-basis labels. Strong topic overlap is not proof of support, and missing overlap is not proof of irrelevance.

### Citation purpose hints

The engine looks for English cues in the sentence. These are possible, overlapping uses, not a complete classification of scientific citations or a judgement about the source.

| Hint | Possible use | Check in the original source |
| --- | --- | --- |
| **Background** | Introduce a field or describe a trend. | Whether the cited work shows the trend you describe. |
| **Fact or mechanism** | Establish a fact, mechanism or premise. | The actual claim and its physical or experimental conditions. |
| **Method or tool** | Name an algorithm, model or software. | The original method, relevant implementation and version. |
| **Comparison** | Compare results with measurements or benchmarks. | Values, units, uncertainty and matching conditions. |
| **Context** | No clear purpose cue was found. | The passage relevant to your sentence. |

For example, an ML paper may be useful background without supporting a claim about hydrogen ignition. A paper mentioning the right fuels can still use different pressures, temperatures or mechanisms. The hints help you choose what to read. They do not settle those differences.

### What matching uses

A short excerpt comes from the stored abstract, not a generated summary. If a project entry omits its abstract, a selected library can supply one after an identifier match or an exact match of title, contributor names and roles, and year. A key alone is insufficient. This does not rewrite the project entry.

<details>
<summary>Matching limits and resource use</summary>

The engine uses local word overlap, limited abbreviation expansion and exact numeric tokens. It does not resolve contradictions, convert units, verify historical trends across papers or infer experimental agreement. A matching number is not a validated result.

H₂, H2 and hydrogen share a term, as do NH₃, NH3 and ammonia. Water and ammonium remain distinct. Recognised phrases and their abbreviations, such as machine learning and ML, count once rather than adding duplicate terms. Numeric matches alone cannot produce Topic match. These are explicit lexical rules, not chemical or scientific reasoning.

Indexes are reused while writing and refreshed after a catalogue or library-selection change. Retrieval reads up to 2,000 title characters and 12,000 abstract characters per record. Stored metadata and inserted bibliography entries retain their full text. No model, vector database, network request or PDF scan is required while typing.

Markdown retains the reference picker and citation copying. It does not display these inline recommendation labels.

</details>

Inserting a library citation adds its BibTeX entry to the chosen project bibliography. Choose a destination if several bibliographies exist. A project without one receives `remile-references.bib`, which must be connected through its bibliography configuration. Existing entries are reused. Conflicting keys stop insertion. Removing a citation does not remove its bibliography entry.

Right-click a citation and choose View reference source to inspect metadata and a matching managed PDF. A matching key alone never attaches a different paper. Ask about source sends a question only when submitted. Without a selected PDF, it receives bibliographic metadata only.

Select text on a PDF page and choose Save selected passage to retain its reference ID, PDF hash, page, text range and extracted text. Selecting the passage returns to its source. A missing or changed attachment cannot serve as verified evidence. Saving does not insert manuscript text or assess whether it supports a claim.

In Search, Save reference beside Open collects the PDF into a selected Reference library. The original file and search position are retained. A unique matching record is reused. Resolve ambiguous duplicates before collecting again.

## CLI

The [CLI](../cli.md#reference-library) shares the native catalogue and access checks. Commands work without a document window:

```sh
remile reference storage
remile reference libraries
remile reference list --query fluid --sort year --order desc --limit 20
remile reference show --id UUID
remile reference export --library UUID --output /absolute/new.bib
```

Reads return stable record IDs and revisions. Existing-record writes require the expected revision. Exports require a new output file. Native views observe catalogue changes through directory events. Search indexes, accounts and device caches stay local.
