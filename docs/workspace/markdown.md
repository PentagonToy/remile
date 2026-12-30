# Markdown

A small place for notes that can grow into something more.

## Begin writing

1. Open a Markdown file, or choose Markdown from Home.
2. Use **Edit** for source, **Read** for the formatted page, or **Split** for both.
3. Save your file. Use Export when you need a PDF.

Source line numbers are on by default. Change **Settings → Markdown → Line numbers** to hide them.

## Add a little structure

In **Split**, formatting and Find sit above **Source**. Zoom and preview controls sit above **Preview**. The brass line at the top of a pane indicates where keyboard commands go. In a narrow window, the ellipsis menu holds tools that do not fit in the command row. The Format tools insert headings, links, lists, maths, and code. Pasting cells from a spreadsheet creates a table. In a pipe table, Tab and Shift+Tab move between cells. Return moves down a row and adds a row when you reach the end.

Paste maths from ChatGPT or another editor to convert `\(…\)` to `$…$` and `\[…\]` to `$$…$$`. Code examples and existing dollar delimiters stay as written. Undo removes the paste in one step.

The preview supports aligned and multiline equations, matrices, `array` with plain `l`, `c` and `r` columns, and commands such as `\boxed`, `\cfrac`, `\xmapsto` and `\xrightleftharpoons`. When a formula shows its source, hover over it to see the reason.

The arrow beside a web link in Markdown or Search means it opens in your browser.

Keep local images beside the document or in a subfolder. Remote images use a local cache so revisiting a page can reuse downloaded images. The source's cache policy controls refreshes. Online access is required to load remote images. PDF export uses local images and supported formulae.

## Find and replace

Press `⌘F` to open Find below the source. Read mode switches to Edit so matches and replacements refer to the actual Markdown text. `⌥⌘F` opens Find and Replace. Use `⌘G` and `⇧⌘G` for the next and previous match. Match case, whole words and regular expressions are available beside the query or in Search options in a narrow pane. Escape closes the bar. Replace All is one undoable edit.

Find and TeX command suggestions run locally. Find releases its result snapshot when closed, and it does not trigger AI suggestions. Inside maths, type a backslash and a letter to see supported TeX commands, or press `⌥Escape` after a backslash. Use the arrow keys to preview a maths template and press Tab or Return to insert it. [Inline writing suggestions](../assistant.md#inline-suggestions) use your chosen provider.

Select a formula and choose **Equation Templates → Save Selection as Template** from the context menu. Markdown and LaTeX share the same templates. Choose a template by name to insert its saved source. Insert a formula saved without delimiters inside `$…$` or `$$…$$` to render it.

Use Outline to move between headings. Opening or closing it keeps the editor and preview in place. The short transition honours Reduce Motion.

## Settle into the page

**Settings → Markdown** controls source size, spelling, line numbers, and live preview. The default source size is 16 pt. A saved size stays in place. [Writing assistance](../assistant.md) is available when you want another look at a passage.

## Buttons at a glance

| Button | What it does |
| --- | --- |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/sidebar.svg" alt="" width="24" height="24"> **Outline** | Show headings and move around the document. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/left.svg" alt="" width="24" height="24"> **Show in source** | Find the preview selection in the source. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/right.svg" alt="" width="24" height="24"> **Show in preview** | Find the source position in the formatted page. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/books.svg" alt="" width="24" height="24"> **Reference** | Find and insert a citation. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/eye.svg" alt="" width="24" height="24"> **Review edits** | Show or hide edits applied through the remile CLI. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/chat.svg" alt="" width="24" height="24"> **Ask** | Ask about the document. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/more.svg" alt="" width="24" height="24"> **More** | Secondary tools and Markdown settings. |

[Shared buttons and status marks](../buttons.md)

[Images, maths and completion details](../details/features.md#markdown)

Spelling and grammar shows the affected text and available corrections. Choose Writing language in that panel to use British English, American English or another installed language. Select a word to reveal it in the source.

Double-click a flagged term and choose **Add to Dictionary** below the spelling suggestions. Markdown, LaTeX and Writer share the same personal dictionary. Open **Personal Dictionary…** under **Editor** or in General settings. Macs using the same remile storage folder share added and removed terms.
