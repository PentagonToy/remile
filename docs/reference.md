# Reference

Give the papers you return to a place of their own.

## Start a library

Open Reference from Home. Use Add or drop PDF and BibTeX files into Harbour. Imports copy PDFs into managed storage and leave the originals alone. Imported entries are available as soon as the files are added. When online, remile checks missing metadata in the background. Choose **Stop** to end that check and keep the imported entries.

<figure class="remile-harbour-figure">
  <img class="remile-art-light" src="../others/brand/scenes/remile_harbour-focus_light.svg" width="230" height="230" alt="The Harbour artwork, with a lighthouse beyond a stone breakwater and quay">
  <img class="remile-art-dark" src="../others/brand/scenes/remile_harbour-focus_dark.svg" width="230" height="230" alt="The Harbour artwork, with a lighthouse beyond a stone breakwater and quay at night">
</figure>

Harbour sits above Settings in the Reference sidebar. When a file enters the drop area, the outline highlights. Collapse Harbour when you want more room for your libraries.

Create libraries and collections from the sidebar context menu. Drop a PDF onto a record when you want to attach it to that reference.

Right-click a library or collection and choose **Rename…** to change its name. Return or a click elsewhere saves a valid name. An empty name cancels when you leave the field, and Escape cancels the edit. Renaming keeps its references and collections together and supports Undo.

## Add from a link

In current development builds, choose **Add → Find a paper…**. Paste a public HTTPS link or search by DOI or title. Choose **Add PDF to Library** when a PDF is ready, **Add without PDF** to save the paper’s citation, or **Add Web Page** to cite a website.

You can save a citation while the PDF lookup is still running.

Right-click a reference and choose **Open PDF** to read an attachment. To find a PDF, choose **PDF → Find a paper…**, then **Attach PDF** when a match is ready. [PDF and link lookup →](details/reference.md#pdf-access)

## Connected notes and PDF storage

Connect reMarkable notes to a paper from the reMarkable context menu. Confirmed DOI or arXiv matches can link automatically. Similar metadata requires review. The paper keeps its metadata, key and original PDF, with linked notes following later source updates.

In the reMarkable entry, **Near handwriting** shows a nearby line below the page preview when a single ink area clearly matches it. If the background changes or the location is ambiguous, use the page preview.

Identical PDFs share storage automatically. Confirmed DOI or arXiv matches also connect available PDFs to metadata-only records. Each reference keeps its own fields and citation key. Removing an attachment keeps it detached from automatic sharing.

Opening a shared PDF gives that reference an independent editing path. APFS keeps unchanged bytes shared. Other storage uses an independent copy for editing.

## Find and organise

Libraries contains local libraries, reMarkable and imported Zotero sources, with Trash at the bottom. Collapse Libraries to hide the whole list. All references searches across these sources, excluding Trash. Select an individual library to narrow the results. New items added from All references go to My library. Search by the details you remember. Click a column heading to sort, then click again to reverse the order. Drag a heading's edge to adjust its width.

Press **⌘F** to search the current library view. Return moves focus to the results. Use the arrow keys to select a reference, then press Return to open its PDF when available.

PDFs are saved locally first. While online, remile can use a detected DOI, arXiv ID or publisher item identifier (PII) to fill missing details without AI.

Double-click a metadata value or citation key to edit it. Click **Type** to choose a reference type. Expand **Abstract** below the dates to read an available abstract.

To update several references together, select them and choose **Update metadata…** from the context menu. remile reads attached PDFs and checks online sources when available. Review the changes and choose **Apply selected**. [Metadata lookup details →](details/reference.md#metadata-lookup)

Web pages use a globe, newspaper articles use a newspaper, conference papers use a podium, and reports use a document icon. Imported website, news and report types are recognised alongside standard BibTeX types such as `online` and `techreport`. A URL alone does not change a paper's type.

The interface uses **Thesis** for `mastersthesis` and **Dissertation** for `phdthesis`. BibTeX keeps its original type names. University uses `school`. Explicit degree statements on the first three PDF pages can identify a degree locally. Imported Zotero thesis types retain their degree when supplied.

In **Edit reference**, the **BibTeX** tab shows the current entry. Changes carry between **Details** and **BibTeX**.

Right-click a reference and choose **Regenerate citation key** to regenerate its key, or **Lock citation key** to keep it during regeneration. **Unlock citation key** allows regeneration again. Locking and unlocking work on a mixed selection of locked and unlocked references. You can still edit a locked key manually.

Edited books can list editors instead of authors. **Author / Editor** shows their names with `(ed.)` or `(eds.)`. New citation keys use the first editor's surname when no author is recorded. [Names and keys →](details/reference.md#columns-and-keys)

Leading A, An and The are skipped when generating title words for citation keys. A Priori and A Posteriori are kept as single terms. The one-word and two-word presets remain available. This title-word rule applies to new or explicitly regenerated keys.

## Cite while writing

Use the book button and **Use for citations** to check one or more libraries for the current document. Then choose a reference and its bibliography destination. In LaTeX and Overleaf, type `\cite{` to search keys, titles, authors and stored abstracts. Each candidate shows the title, contributors and year when available. The selected candidate shows its citation key and source. Arrow keys move through the list. Return or Tab inserts a key, and Escape closes the list. A gold plus marks candidates that can be added to the same citation. remile inserts the LaTeX comma when needed.

## How citation suggestions are ordered

The preceding sentence helps put related sources first. An explicit key prefix still takes priority. Matching works offline with titles and stored abstracts. Use **Update metadata…** while online to look for a missing abstract.

An inserted library reference is added to the selected project bibliography. A conflicting key asks for attention. To refresh an entry already in the project, copy the updated BibTeX from Reference and replace that entry under the same citation key.

## Review before tidying

Clean up reviews metadata and duplicates within the current library or collection. Matches in other libraries do not highlight rows. Choose Merge all to combine every checked group, or uncheck groups to merge selected ones. Open a group to choose its base record and resolve individual fields. Distinct PDFs and Zotero source identities are retained. Merged entries are removed without going to Trash. One Undo restores a batch merge.

Undo and Redo cover recent changes. In Trash, select one or more references and choose **Delete Permanently…** from the context menu. **Empty Trash…** removes every discarded item. Both actions ask for confirmation and keep PDFs shared with other references.

## Storage and other Macs

Keep the library in a local or synced folder. On another Mac, open the same remile storage folder. Edit from one Mac at a time. [Set up shared storage →](storage.md#connect-another-mac)

## Presets

Save supported preferences to a preset and load it on another Mac. Accounts and library paths stay local. [Save a preset →](storage.md#presets)

## Buttons at a glance

| Button | What it does |
| --- | --- |
| <img class="remile-guide-symbol" src="../others/symbols/guide/cleanup.svg" alt="" width="24" height="24"> **Clean up** | Review metadata and duplicate candidates. |
| <img class="remile-guide-symbol" src="../others/symbols/guide/key.svg" alt="" width="24" height="24"> **Keys** | Regenerate citation keys after confirmation. |
| <img class="remile-guide-symbol" src="../others/symbols/guide/folder.svg" alt="" width="24" height="24"> **Library** | Organise references into libraries and collections. |
| <img class="remile-guide-symbol" src="../others/symbols/guide/pdf.svg" alt="" width="24" height="24"> **PDF preview** | Read the selected attachment. |

[Shared buttons and status marks](buttons.md)

[Keys, metadata, attachments and saved passages](details/reference.md) · [AI review](assistant.md)

The preview starts with the selected title. Double-click it to edit. Abstract appears last and stays folded until opened.
