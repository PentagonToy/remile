# Search

Find the passage you remember, even when the filename has slipped away.

## Search your folders

1. Open Search from Home.
2. Add a PDF or Markdown folder to Library and let it index.
3. Enter a word or phrase and press Return.

Use quotation marks for an exact phrase. Results keep the page context beside the match. Open a result to continue reading, or choose **Save reference** to keep the paper in [Reference](../reference.md).

Open **Search filters** beside the query to choose a folder, part of a filename or a format. These filters apply to the whole library before results are ranked and divided into pages. Turn on **Require all words** to require every entered word or quoted phrase on the same PDF page or Markdown section. Quotation marks also require words to appear together and in order.

Press **⌘F** to return to the search field. Use **⌘G** and **⇧⌘G** to move between results. Choose **Stop search** to cancel a search in progress.

Right-click a PDF result or its preview title and choose **Open PDF** to continue reading at the matching page. **Reveal in Finder** is available from the result menu, including when results are sorted by Rank.

## Keep it current

Choose **Update Index** in the Library’s **…** menu to check all folders after files change. Use the same command in a folder’s **…** menu to update that folder alone. remile reads new and changed files, retries files that previously failed and keeps the indexed text of unchanged files. Use **Add Folder…** to add and index a folder.

Open **Index Status** from the Library or a folder’s menu. Filter by filename or switch between all files, issues, failed files and pages without text. **Retry failed files** appears when there are failures in the current scope. For one scan, choose **Open for OCR**, use **Scan & OCR** in the reader and press **⌘S** to save the text layer.

Choose **Update Index with OCR…** and confirm to add searchable text to eligible scans in the existing PDF files and index the saved result. **Stop** cancels remaining work and keeps PDFs already saved. Signed and protected files are skipped.

In a folder’s **…** menu, choose **Rebuild Index** to read every file in that folder again, or **Search This Folder** to use it as the search scope. Removing a folder clears its index entries and reclaims unused database space where possible.

Keyword results appear first. Apple Intelligence can then refine a natural-language question on a supported Mac. Standard search remains available offline and needs no AI account.

Use the arrows beside the result sort menu to browse further matches. Each page holds up to 200 matches. The sort menu switches between grouped documents and ranked matches on the current page.

## Search the main text

Detected reference lists are left out by default. To search them too, enable **Include bibliography matches** in Settings → Search. Uncertain sections stay searchable.

Search recognises forms such as `H₂` / `H2`, `ε` / `epsilon` and typographic ligatures. Search can also join words split across PDF line breaks. Original documents are unchanged.

Search reuses its prepared index between launches.

## Find evidence for a sentence

Enter one sentence in Search, then click the magnifying glass with a sparkle. Clear **Require all words** first. Folder, filename, and format filters still apply. Press Return for a keyword search instead.

Choose a provider under **Settings → AI → AI assistance → Find evidence**. The Search toolbar also lets you switch between ChatGPT and GitHub Copilot when Copilot is connected for evidence. A checkmark shows the selected provider. **Work Offline** pauses evidence checks. Ask keeps its own provider. [Connect GitHub Copilot](../assistant.md#github-copilot)

Enter a full claim to check what the sources support. If the model recognises a topic such as *filtered reaction rate* without a claim, remile labels the results **Context only**. For a general principle, remile favours direct explanations in books and reviews when it can identify them. For an application, it prioritises the authors’ own work.

The model identifies the concepts in your claim and alternative ways to express them. Your Mac checks where those terms occur together across the filtered index, then ranks passages and looks for duplicate copies. A page that mentions the right terms may still describe a different relationship.

**Find evidence** shows progress while ChatGPT or GitHub Copilot checks the passages. The ranked list and the first passage appear together when the review finishes. If you stop the review or it fails, you return to your previous results and PDF position. Choose **Try again** from the evidence button to retry a failed review.

remile sends the strongest candidates to the chosen provider in batches of up to 24 passages. For large searches, the provider screens shorter excerpts from lower-ranked candidates to decide which need a full review. Your provider’s usage limits apply. Copilot requests use your GitHub allowance separately from ChatGPT. The number of requests depends on the claim and the library.

**Cached** means remile reused a completed review without making another request. It keeps up to four reviews in memory for the same index, filters, account session, and model. Changes to a candidate file or to the index invalidate the review. Refresh the index to include new documents.

Search can miss relevant work, including evidence split across pages, figures, scans, or terms outside the search plan. The count shows passages reviewed, not every document in your library.

Select a result to read the full excerpt and check it on the PDF page or in the Markdown section. The explanation is the model’s assessment. The quotation comes from the source. **Original study** identifies the authors’ own work. **Cites earlier studies** means the passage summarises other research. Follow its references to find the original experiments. **Explanation** marks a definition or principle. **Unclear attribution** means the passage does not establish whose finding it is.

**Supports the claim** means the passage covers the whole claim. **Supports part of the claim** means a condition or part of the statement still needs evidence. **Context only** explains the topic. **Contradicts the claim** points to an opposing finding under comparable conditions. Check the original study and its conditions before citing. remile checks that the quoted text occurs in the source, but the model can misinterpret it.

### Save and cite a result

Choose **Save reference** from a PDF result. When a matching passage is selected, remile saves its page location with the reference. If a LaTeX source file is open, **Save and cite…** opens the editor with that reference selected. Choose **Insert citation** to add it at the cursor and update the selected bibliography. If the same PDF is already saved, choose **Save passage…** for a new excerpt or **Cite reference…** to reuse the saved reference.

## Buttons at a glance

| Button | What it does |
| --- | --- |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/folder.svg" alt="" width="24" height="24"> **Library** | Choose folders and update their indexes. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/sparkles.svg" alt="" width="24" height="24"> **Find evidence** | Check a sentence against passages in your indexed documents with ChatGPT or GitHub Copilot. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/chat.svg" alt="" width="24" height="24"> **Ask** | Ask about search results beside the PDF. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/books.svg" alt="" width="24" height="24"> **Save reference** | Collect this PDF into a Reference library. |

[Shared buttons and status marks](../buttons.md)

[Ranking, indexing and result controls](../details/features.md#library-search) · [Ask about a document](../assistant.md)

Update Index also prepares the search engine before reporting completion. The final stage shows “Preparing search…”. Ranking is recalculated across the library after content changes, using indexed text without reading unchanged PDFs again.
