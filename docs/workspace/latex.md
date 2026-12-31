# LaTeX

Stay close to the source, with the finished page beside it.

## Open and compile

1. Choose **LaTeX** from Home to open an untitled draft. To open an existing project, drop its folder or source ZIP onto the LaTeX button.
2. Choose the main document if asked.
3. The first compile starts automatically with your local TeX installation. Choose Compile or press `⌘Return` after later edits.

LaTeX and Overleaf reuse the last successful local preview when the project is unchanged. After a text edit, remile reuses build files where possible. Choose **Recompile from scratch** after changing external inputs or installed packages. Submission checks always start fresh.

Save chooses a folder for a new draft. An unchanged draft closes quietly. Edited drafts ask whether to save, discard or stay. Working copies remain in remile’s private draft folder until saved or discarded.

A source ZIP opens into a new project folder. The ZIP stays unchanged. Source remains editable if compilation fails.

## Continue on another Mac

Choose the same remile storage folder on both Macs. Open the same Overleaf project or use the same relative project path in iCloud Drive, a matching CloudStorage folder or remile storage. For local LaTeX, sync the project folder itself as well.

When you close the project or switch away from remile, it saves the active source file and its reading position. Open the project on the other Mac after the folder finishes syncing. The caret returns to its saved position if the file content still matches. Opening a specific file takes precedence.

Groups, the main document and your choice of Reference libraries and bibliography follow the project. Equation templates are shared across projects. Each Mac keeps its own expanded groups and TeX installation. Avoid changing the same setting on two Macs at once.

## Find your way

After a jump, press `⌘[` to return to your previous source position or `⌘]` to go forwards. These shortcuts work within a file and across files in LaTeX and Overleaf.

Drop files or folders into **Files** or onto a project folder. Folder imports keep their nested structure. Compiling refreshes the list after changes made outside the app. To list or move files from a terminal, use the [CLI](../cli.md#open-editor).

Use **Files** to browse the on-disk project and **Groups** to organise files without moving them. **Outline** marks the section at the caret and lets you jump to any heading. Click a file to open it, or press Return on a selected file. Use **Filter files** to find a name or relative path. Hover over a shortened name to see the full path.

Open logs and other plain-text files from **Files** to read and copy them in the preview. For large logs, the preview shows the end of the file. Use **Open in TextEdit** in the preview toolbar to see the full file.

Right-click a file, folder or collection and choose **Rename** to edit its row. For a file such as `figure.svg`, typing replaces the selected name `figure` and keeps `.svg`. Return or a click elsewhere saves a valid name. Escape cancels. EPS, SVG and raster graphics use the image icon. PDFs use the document icon. Choose **New file** on a folder or collection to name the file inside it. A file created in a collection is also listed in **Files** at its project path. You can drag files to **Drop to Trash** from either **Files** or **Groups**.

Open the main document to see the project outline. Other files show their own headings. Click a disclosure arrow to fold a section, or click the heading to jump to it. Drag the divider to give either the source or PDF more room.

Use **Fit** to show the whole PDF page within the available space. The zoom menu offers **Fit height** and **Fit width**. Recompiling keeps your place in the preview. The same behaviour applies in Overleaf.

Select a file in **Files** or **Groups** to switch source. Edits stay in the project when you switch files. **Command-W** closes the project through the usual save confirmation.

Source line numbers are on by default. Change **Settings → LaTeX → Line numbers** to hide them. Source text defaults to 14 pt, and a saved size stays in place. Both settings apply to Overleaf sources.

Double-click in the PDF to return to the corresponding source. Word context refines the target when it matches clearly. Ambiguous text and figures keep the SyncTeX location. Selecting text alone does not move the source.

Type `\cite{` to search as you write, or press **⇧⌘R** to open Reference. When your search has one match, press **Return** to insert the citation. Press **Escape** to close the panel. [Find and add citations →](../reference.md#cite-while-writing)

Type `\input{`, `\include{` or `\includegraphics{` to see matching project files. Keep typing to narrow the list by filename or folder path. `\ref{…}` and `\eqref{…}` suggest labels from the project. Completing a supported `\begin{…}` inserts its matching end and places the cursor inside. These suggestions use local project data without a network request.

## Export

Choose **Export** in LaTeX or Overleaf to save the PDF, a Word document, Markdown or the project source ZIP. Compile the current source before exporting Word or Markdown. Both formats contain editable text from the PDF. Use the [CLI](../cli.md#rendered-latex-text-and-editable-exports) to select pages or a TeX file.

## Find and complete

Press `⌘F` to open Find below the source. `⌥⌘F` also opens the replacement row. `⌘G` moves to the next match and `⇧⌘G` to the previous one. Match case, whole words and regular expressions are available beside the query or in Search options when the pane is narrow. Escape closes Find. Replace and Replace All are undoable. In regular expressions, `$1`, `$2` and later groups refer to captured text.

Wrapped source lines follow their existing indentation without changing the file. [Inline writing suggestions](../assistant.md#inline-suggestions) appear at the caret.

Place the caret next to a bracket to see its partner. A red outline marks a bracket whose partner is missing within the inspected source.

Type `\` to see common commands for prose or maths. Keep typing to narrow the list. If no command starts with your letters, try an abbreviation such as `\frc` for `\frac`. Use the arrow keys to choose, Tab or Return to insert, Escape to dismiss and `⌥Escape` to reopen the list.

**Settings → LaTeX → Live equation preview** shows the equation at the cursor. An incomplete edit dims the last valid preview. Compile to check custom commands.

| Inside an equation | Action |
| --- | --- |
| Subscript or superscript | Type `_` or `^` with automatic pairing on. |
| Fraction | Select the numerator and press `/` with automatic pairing on. Type the denominator, then press Tab to leave. |
| Matrix or `cases` | Tab and Shift-Tab move between existing cells. Accepting a suggestion or leaving an argument takes priority. |

Automatic pairing also works for ordinary braces, brackets and parentheses inside equations. Type `\left[` to insert `\right]`, or use a sized opener such as `\bigl(` to insert `\bigr)`. The cursor stays inside the pair. Press Tab immediately before an inserted TeX closer to move past it.

Inside maths, try `@/` for a fraction or `@a` for alpha. The list previews supported templates. Completing a command before existing braces keeps the arguments.

In an `align` environment, the preview highlights the equation row at the cursor. To reuse a formula, select its source and choose **Equation Templates → Save Selection as Template** from the context menu. Choose the template by name from the same menu to insert it.

Completion uses your project files for paths, labels, and commands defined with `\newcommand` or `\DeclareMathOperator`, including definitions in project style and class files. It also recognises selected commands from declared packages, such as `\ce{}` from `mhchem`. Press Return or Tab after typing a complete command name to add its required braces, even while suggestions are still loading. The cursor moves inside the first argument. Project-defined environments receive a matching end.

Suggestions use a bounded, lazy project index off the UI thread. Very large files or projects may have definitions outside that index. The source remains editable and compilation still uses the complete project.

## Ask about your manuscript

Open the speech bubble for source-linked questions using your selected assistant. Choose **Review manuscript** above the message field to use your saved review criteria. This works without an Overleaf account.

## When a build needs attention

Open the build log beside **Compile**. Start with **Check first** when a build fails. Use **Go to source** to open the file or line, and **Terminal** for the full compiler output. If the source has changed since the build, select **Recompile** for current diagnostics.

The last complete PDF stays visible when a build fails. Before the first successful build, remile can show a partial preview if the compiler produces one. A green check means the PDF matches the current source.

If the compiler cannot find your TeX tools, open **TeX setup → LaTeX settings** and choose the binaries folder under **Typesetting**. For a missing package, **TeX setup** shows package-specific guidance.

In **Settings → AI → AI assistance → LaTeX fixes**, choose **ChatGPT** or [**GitHub Copilot**](../assistant.md#github-copilot). For Copilot, connect **Evidence & fixes** first. **Manual** hides the repair button.

Select the provider icon beside a build error. Choose **Suggest Fix** to send the relevant source and compiler diagnostics. Compare **Current** with **Suggested**, then choose **Apply and compile** or dismiss the suggestion.

<details>
<summary>Watch ChatGPT correct a misspelled command</summary>

<img src="../assets/latex-repair.webp" alt="A misspelled LaTeX command stops the build. ChatGPT suggests a correction, and applying it recompiles the PDF." width="960" loading="lazy">

</details>

Open **Writing tools → Submit → Check…** or **Compile → Submission check**. remile checks the current editor contents with three pdfLaTeX passes, excluding separate bibliography files and cached output. Expand **Source issues** to jump to a problem when its location is known.

If a classic BibTeX bibliography needs embedding, choose **Embed references and recheck**. remile checks a temporary copy and compares its final PDF text with the normal build. **Original issues** still lists the findings from the unchanged source. If the copy needs multiple passes, check that the journal allows them.

| After the copy passes | Result |
| --- | --- |
| **Export ZIP…** | Save the verified copy without changing the original. |
| **Apply to original** | Update the main file in the editor and check the original again. Press **⌘Z** to undo the edit. |

Choose **Anonymous review check** to check a successful build for author metadata, email addresses on the first PDF page, and plain-text LaTeX author names visible on that page.

Use **Settings → LaTeX → Check LaTeX Environment** to inspect the local tools. remile provides guidance before any package installation.

Click the source background control beside the text size to switch between **Default** and **Paper**. Default follows the app appearance. Paper stays softly white.

The terminal and PDF share one button. Open logs, then click the PDF icon to return to the previous preview position.

## Writing tools

Double-click a flagged term in the source to add it to the shared personal dictionary. Manage terms under **Editor → Personal Dictionary…** in LaTeX settings or in General settings.

| Tool | What to expect |
| --- | --- |
| **References → Citation check** | Sends cited DOIs to OpenAlex. Review title, first author, year and retraction flags. Missing results stay unverified. Click a file and line to open the bibliography entry or an in-text citation. Expand **Matching references** to see verified matches. |
| **References → Unused references** | Review removals and spacing in active `.bib` files. Extra blank lines between entries become one, even when all entries are cited. Comments and paragraphs inside entries stay intact. |
| **Write → Unused acronyms** | Review unused definitions by file and line. |
| **Embed references** / **Restore references** | Preview the bibliography before embedding it. Restore requires the original files and an intact embedded block. |

Apply the reviewed cleanup or go back without editing. **⌘Z** restores all affected files together.

<details>
<summary>Watch how to embed a BibTeX bibliography</summary>

<img src="../assets/latex-writing-tools.webp" alt="Writing tools previews embedding the bibliography in the LaTeX source, then applies the change." width="960" loading="lazy">

</details>

## Buttons at a glance

| Button | What it does |
| --- | --- |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/sidebar.svg" alt="" width="24" height="24"> **Files and outline** | Show the project navigation. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/chat.svg" alt="" width="24" height="24"> **Ask** | Ask about the source or open manuscript review. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/sparkles.svg" alt="" width="24" height="24"> **Editor tools** | Review source transformations before applying them. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/eye.svg" alt="" width="24" height="24"> **Review edits** | Show or hide edits applied through the remile CLI. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/history.svg" alt="" width="24" height="24"> **History** | Compare saved local source versions. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/terminal.svg" alt="" width="24" height="24"> **Build logs / PDF** | Open compiler output; click again to return to the previous PDF position. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/books.svg" alt="" width="24" height="24"> **Reference** | Choose citations and their bibliography destination. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/export.svg" alt="" width="24" height="24"> **Export** | Export PDF, Word, Markdown or project sources. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/play.svg" alt="" width="24" height="24"> **Compile** | Build the PDF. The adjacent menu holds build options. |

[Shared buttons and status marks](../buttons.md)

## Read the build status

| Mark | Meaning |
| --- | --- |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/terminal-error.svg" alt="" width="24" height="24"> **Terminal · red dot** | Errors, a failed build or a setup issue. Open Build logs and start with the first-priority issue. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/terminal-warning.svg" alt="" width="24" height="24"> **Terminal · yellow dot** | Warnings without errors. Open the log to review them. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/terminal.svg" alt="" width="24" height="24"> **Terminal · no dot** | No error or warning mark for the last result. This alone does not mean the PDF is current. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/check.svg" alt="" width="24" height="24"> **Green check** | The PDF matches the current source. |
| <img class="remile-guide-symbol" src="../../others/symbols/guide/stale.svg" alt="" width="24" height="24"> **Dashed circle** | Source changed since the PDF was built. Compile to update it. |

During compilation, the terminal dot waits for the new result. Your source stays editable when a build fails.

[Compiler, files and history details](../details/features.md#latex) · [Review a manuscript](../manuscript-review.md) · [LaTeX assistance](../details/assistant.md#writing)
