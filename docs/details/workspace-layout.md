# Workspace layout and motion

## Interface principles

Keep the document in front. Use familiar macOS controls, quiet surfaces and the current theme’s accent for selection or the main action. Keep the lighthouse in places where it has room.

| Element | Pattern |
| --- | --- |
| Text | Align titles, paragraphs and lists to the leading edge. Align table headings and values consistently. Centre status illustrations, thumbnails and short empty states. |
| Boundaries | Use a fine rule below document headers and between independently scrolling panes. Resize at the meeting edge and use the accent line on hover and drag. Increase Contrast strengthens the rule. Use spacing and tone within each pane and outlines for focus and drop targets. |
| Icons | Centre 16 pt regular symbols in 20 pt slots with 32 pt toolbar targets. Use 13 pt for secondary details, 22 pt for features and 32 pt for empty states. Give icon-only buttons accessible action names. |
| Copy | One short instruction or status. Aim for two lines at the intended width. Put optional detail in help. Keep important consequences visible. |
| Actions | Name the next action. Use the existing local default at startup. Ask before irreversible changes, account access or disclosures that affect the user's decision. |
| Background work | Start work when needed. Cancel obsolete requests and pause decorative updates when the workspace is hidden. Preserve edits and reading position across navigation. |

Pane defaults follow the task rather than one app-wide width. The main work area gets priority. Apple recommends reasonable minimum and maximum sizes, resizable thin dividers, persistent selection and alternatives for compact windows. These are principles, not a prescribed percentage. The defaults below are remile. product choices.

| Workspace | Navigation | Main area | Details |
| --- | --- | --- | --- |
| Workspaces | Shared navigation above the work area, or a switcher in the LaTeX header | Workspace, editor, or Search and Reference document | The active editor and the open library result remain available |
| Markdown | Outline 16%, bounded to 180–250 pt | Source and rendered preview split equally | Ask is optional |
| LaTeX and Overleaf editor | Files opens as a dock from 980 pt and from the header at smaller widths | Source uses the main pane | PDF, Review, or citation evidence opens beside source from 760 pt or takes the full width in compact mode |
| Overleaf library | Navigation 18%, bounded to 200–280 pt | Project library uses the remainder | None |
| Search | Resizable results with a 32% preferred width | Reading preview uses the remainder. Compact windows switch between results and preview. | Ask is optional |
| Reference | Library sidebar at 840 pt window width and above. Libraries opens a popover at smaller widths. | Reference list with filtering in the command bar | Details displays the inspector beside the list when there is room, or uses the full width of the catalogue area. |

The bounds preserve readable controls at small widths and avoid oversized navigation on large displays. Reference gives empty lists the available main area. In narrow windows, Details opens the preview. References returns to the list and keeps its selection. Reference columns shrink before horizontal scrolling is needed. You can resize panes independently, and saved widths adapt to the current window.

Search starts with a single **Add to Library…** action when it has no folders. Search keeps the same PDF preview mounted when Ask opens or closes. The split reserves at least 280 pt for the PDF and 260 pt for Ask. In narrow windows, Results returns from the document preview to the result list. Opening Ask does not reload the PDF or run an AI request.

Each named split remembers its manually adjusted width. Portable settings include these widths. Reopen a workspace after importing a settings file to apply its saved split widths.

Workspace entry, library layout changes and panels use short transitions. PDF previews keep their reading position when panes change size. Drag anywhere along a divider to resize its panes. The divider takes the accent colour on hover. Turn off **Animations** in **Settings → Appearance** or use macOS Reduce Motion to suppress added motion. Decorative motion stops when the window loses focus or the view closes.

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


## Interface style

Open **Settings → Appearance** and choose **Retro** for monospaced controls, **Pop** for rounded lettering or **Print** for serif type. This changes the headings, navigation, menus and artwork. Your editor font and document layout stay the same. Choose **System**, **Light** or **Dark** separately under **Color mode**. Use the LaTeX settings to choose a syntax theme for the source editor.

## Workspace palette

The [remile design system](../../DESIGN.md#styles-and-themes) defines the colours for each style and their roles.
