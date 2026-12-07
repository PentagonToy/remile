# Workspace layout and motion

Pane defaults follow the task rather than one app-wide width. The main work area gets priority. Apple recommends reasonable minimum and maximum sizes, resizable thin dividers, persistent selection and alternatives for compact windows. These are principles, not a prescribed percentage. The defaults below are remile. product choices.

| Workspace | Navigation | Main area | Details |
| --- | --- | --- | --- |
| All workspaces | Shared navigation above the work area | Workspace, editor or Search/Reference document | Document buttons keep the active editor and the open library result available |
| Markdown | Outline 16%, bounded to 180–250 pt | Source and rendered preview split equally | Ask is optional |
| LaTeX and Overleaf editor | Files 18%, bounded to 180–260 pt | Source and PDF split the remaining width equally | Narrow windows choose Source or Preview |
| Overleaf library | Navigation 18%, bounded to 200–280 pt | Project library uses the remainder | None |
| Search | Results 32%, bounded to 300–460 pt | Reading preview uses the remainder | Ask is optional |
| Reference | Equal initial side panes, each 20% with a 200–320 pt bound | Wide reference list in the centre | Thumbnail and metadata inspector |

The bounds preserve readable controls at small widths and avoid oversized navigation on large displays. Reference stacks its preview below the list when three readable columns no longer fit. Reference columns shrink to readable minimum widths before horizontal scrolling is needed. Saved widths return when space permits. A person can still resize panes independently. Saved widths are clamped to the destination window when restored.

Search keeps the same PDF preview mounted when Ask opens or closes. The split reserves at least 280 pt for the PDF and 260 pt for Ask. Results yield space first in a narrow window. Opening Ask does not reload the PDF or run an AI request.

Each named split remembers its manually adjusted width. Portable settings include these widths. Reopen a workspace after importing a settings file to apply its saved split widths.

Workspace entry, library layout changes and panels use short transitions. PDF previews keep their reading position when panes change size. Drag anywhere along a divider to resize its panes. The divider takes the accent colour on hover. Turn off **Animations** in **Advanced → Interface** or use macOS Reduce Motion to suppress added motion. Decorative motion stops when their window loses focus or their view closes.

## Sources

- [Apple Human Interface Guidelines: Split views](https://developer.apple.com/design/human-interface-guidelines/split-views)
- [Apple Human Interface Guidelines: Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars)
- [Apple Human Interface Guidelines: Layout](https://developer.apple.com/design/human-interface-guidelines/layout)

## Inline names

Existing inline file, folder, collection and project names use Return or a click elsewhere to apply. Escape cancels. The edit keeps its original target when selection changes. New file and folder drafts retain their explicit Return confirmation, and multi-field forms retain Save. Reference metadata uses the same commit and cancel rules with record revision checks.

## Opening unfinished LaTeX

The editor opens readable TeX sources independently of compilation. Main selection uses a valid saved target, root main.tex, a source containing a class declaration, then a stable source fallback. Empty documents and missing command backslashes remain editable. Projects without a readable TeX source receive a specific error. Compilation diagnostics stay inside the workspace.


## Scroll content spacing

App-owned scrolling cards reserve an 18 pt trailing gutter inside their viewport through ScrollContentSpacing. Cleanup, duplicate review, paper search, Reference settings/list/preview, Search result content and combine cards use this spacing. The Overleaf library shares the trailing inset between the search controls and cards in both layouts. Overleaf review cards align with the Comments/Changes selector. Wider established spacing, including the User guide's 28 pt and Home's content padding, stays intact. The Reference list header reserves the same additional gutter as its rows. Native source editors and PDF canvases keep their own scrolling geometry.

Reserve the gutter around the whole card, not just its text, so both overlay and always-visible scrollbars stay separated from the card edge. Keep scrollbar tracks at the viewport edge and retain their native behaviour.


A new, empty Markdown draft closes without a save question. Entered text or whitespace still needs confirmation. Clearing a previously saved document remains an edit and keeps the save question. Explicit Save remains available for an empty draft.


## Workspace palette

The interface uses the following sRGB colours. The original brand artwork uses slate `#202C35`, paper `#F3EFE7`, ivory `#F3EADB`, gold `#926B32` and amber `#D6B777`.

| Role | Light | Dark |
| --- | --- | --- |
| Canvas | `#ECE6DB` | `#1B222B` |
| Content surface | `#F3EDE2` | `#242E39` |
| Navigation | `#E4DDD1` | `#151C24` |
| Editor bar | `#E8E1D5` | `#202A35` |
| Text | `#263645` | `#F3EADB` |
| Secondary text | `#52616D` | `#B4C0CA` |
| Accent | `#805B24` | `#D6B777` |
| Text on accent | `#FFF4DC` | `#202C35` |
| Success | `#3B7059` | `#87AD99` |
| Deletion | `#B03838` | `#E87A75` |
| Warning | `#9E541F` | `#D4945C` |
