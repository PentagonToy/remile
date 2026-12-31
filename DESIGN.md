# remile. design system

## Purpose and scope

remile is a macOS workspace for finding, reading and writing research documents. Give Home the character of a printed opening page. Once a document opens, give the manuscript, PDF or evidence the most space. This guide sets the design direction. See [autocomplete](design/autocomplete.md) for editor completion behaviour.

Use the local Interface studies to inform composition and type. Check dimensions in the Mac app.

| Reference | Observed principle | remile application |
| --- | --- | --- |
| `neo-brutalism-ui-main` | Strong borders, solid offset shadows, bold colours and consistent tokens | Pop uses a cobalt home canvas, firm frames, saturated category headers and direct controls. Limit offsets to raised surfaces. |
| `neobrutalism-components-main` | Repeated border, shadow and type tokens produce a coherent family | Keep Pop's edge, radius and shadow consistent across components; use colour deliberately to identify major groups. |
| `retro-futuristic-ui-design` | A material world built from restrained palettes, device geometry and monospaced controls | Retro uses warm paper, slate, brass, precise frames and pixel-art coast; avoid screen noise, glare or animation over working text. |
| `awesome-design-md/design-md/nintendo-2001/DESIGN.md` | Distinct canvas, panel hierarchy and controlled signal colours in a 2001 website analysis | Reference for Retro's coherent material language; retain remile's slate, brass and pixel artwork rather than copying Nintendo chrome. |
| `awesome-design-md/design-md/dell-1996/DESIGN.md` | An inspired catalogue-era study with framed colour blocks and print-like type | Reference for Pop's expressive colour grouping and typographic character; omit stickers and preserve readable controls. |
| `awesome-design-md/design-md/wired/DESIGN.md` | An inspired magazine study using display serif, reading serif and restrained metadata | Reference for editorial hierarchy and type contrast in Home and reports. |
| `awesome-design-md/design-md/claude/DESIGN.md` | A warm editorial marketing analysis pairing serif headlines with humanist controls | Reference for warmth and type relationships, not its brand colours or marks. |

These are the designated `awesome-design-md` starting points. Consult the relevant full file when designing a surface; do not treat modern minimalism alone as the visual direction or copy a reference's branding.

## Utilities

Local paths for the required tools and references are in the Git-ignored `memo.md` at the repository root.

| Utility | Use |
| --- | --- |
| EasySymbols | Generate every original remile symbol as an Apple custom symbol asset. Keep the SVG original and regenerate the catalogue after changes. |
| impeccable | Review interface hierarchy, typography, spacing and theme-specific behaviour. |
| Peekaboo | Inspect native windows and capture actual app states; distinguish them from concepts. |
| Open Symbols | Study recognisable icon concepts before drawing original artwork; convert the result with EasySymbols. |
| Interface references | Consult the designated Pop, Retro and editorial studies. |

## Design grammar

| Principle | Rule |
| --- | --- |
| Hierarchy | One primary task and a visible route back. Use spacing and type before borders, filled panels or symbols. |
| Panel rules | Align a panel header rule with adjacent headers. Extend structural section rules across the same panel width, including any scroll gutter; keep content itself inset. |
| Scope | Workspace actions belong in its header; item actions stay with that item; batch actions name the selection. |
| Selection | Make all alternatives visible when comparing a small set. A row is the selection target; a separate action commits it. Show selection without relying on colour. |
| Simplicity | Remove decorative icons, repeated labels, nested cards and artwork used only as loading feedback. Keep brand artwork where it has a distinct identity role. |
| Copy | Keep labels and guidance short. Explain only non-obvious consequences, errors or recovery; do not restate a visible control. |
| Continuity | Theme and width changes preserve task order, selection, drafts and document position. Keep focus distinct from selection. |
| Coastal artwork | Keep the same landmarks in both styles. Reserve illustration for Home, the sidebar and Harbour. Respect the artwork preference. In Appearance, reuse the actual sidebar banners to preview the styles. |
| State | Show progress, failure and recovery beside the affected work. Preserve drafts on recoverable failure; do not describe an incomplete search as empty. |
| Accessibility | Provide names for icon-only actions, visible focus, sufficient contrast, keyboard access and meaningful non-colour state. Retained workspaces behind the active view must not expose actionable controls. Respect Increase Contrast and Reduce Motion. |

## Styles and themes

Choose **Pop** or **Retro** in Settings → Appearance. Both use a newspaper's hierarchy for reading and a typewriter's precise spacing for small labels in Retro. Keep one layout and let users select System, Light or Dark independently. LaTeX syntax colours remain a separate preference.

| Style | Identity | Shared behaviour |
| --- | --- | --- |
| Pop | Cobalt Home, lively cyan and rose accents, paper surfaces, firm edges and short offsets on raised controls | Same hit areas, hierarchy and interactions as Retro. Preserve character in light and dark. |
| Retro | Warm paper and slate, brass accents, monospaced controls, near-square frames and pixel-art coast | No decorative selection line. The Home pixel artwork's night beam respects activity and motion preferences. |

Use semantic roles from [RemilePalette](Sources/Remile/App/Design/RemilePalette.swift), rather than hard-coding appearance in screens.

| Role | Pop light | Pop dark | Retro light | Retro dark |
| --- | --- | --- | --- | --- |
| Canvas | `#F5F0E7` | `#191B2A` | `#F5F0E7` | `#171F27` |
| Home canvas | `#3953AF` | `#23356D` | `#F5F0E7` | `#171F27` |
| Home group accents | `#B8E5E5` / `#F2C5D8` | `#9ACDD1` / `#DFAEC4` | Canvas and ink rule | Canvas and ink rule |
| Pane | `#E9E8F7` | `#212339` | `#E9E0D2` | `#121A21` |
| Toolbar | `#F4E9D1` | `#29283B` | `#EEE4D5` | `#25313D` |
| Input | `#FFFDF6` | `#1B1E31` | `#F8F1E4` | `#131C25` |
| Ink | `#252033` | `#FFF4E4` | `#283541` | `#F3EADB` |
| Secondary ink | `#554B6A` | `#C4C6DF` | `#556473` | `#B5C2CC` |
| Accent / focus | `#423897` | `#B9C9FF` | `#805B24` | `#D6B777` |
| Primary fill | `#FFDB64` | `#FFDB73` | `#805B24` | `#D6B777` |
| Primary ink | `#241D2E` | `#241D2E` | `#FFF4DC` | `#202C35` |

Use semantic success, warning and deletion roles with text or accessible descriptions. Check ordinary text at ≥4.5:1 against its actual surface; do not infer contrast from a token alone.

## Measurements and type

Values are AppKit points and refer to [RemileControl](Sources/Remile/App/RemileControls.swift), [RemileType](Sources/Remile/App/RemileStyle.swift) and [RemileDialogSize](Sources/Remile/App/RemileModal.swift). Preserve user-selected editor sizes.

| Element | Standard | Reason |
| --- | --- | --- |
| Action | ≥28 pt high, 10 pt horizontal padding. Pop uses a 1 pt offset for standard buttons and menus, 2 pt for primary buttons. | Preserve the printed edge without crowding adjacent controls. |
| Toolbar icon | 32 × 32 pt hit area; 20 pt slot | Consistent target and alignment. |
| Spacing | 8 pt related controls; 12 pt rows; more between groups | Show relationships without extra boxes. |
| Workspace bar / query | 40 pt nominal / ≥34 pt | Align controls; wrap before truncating actions. |
| Control type | Pop 14 pt sans; Retro 13.75 pt mono | Equivalent prominence across styles. |
| Reading hierarchy | 24 pt page heading, 17 pt open document, 15 pt entry or tab | Set names in the same serif as Home. Keep tools and metadata in the interface typeface. Truncate filenames in the middle. |
| Section / dialog title | 14 pt semibold / Pop 17 pt, Retro 16.75 pt semibold | Hierarchy without an additional icon. |
| Menu | 28 pt rows; 152–480 pt wide; at most 10 visible rows | Keep labels and shortcuts aligned. |
| Popover | 320 pt for compact filters; 480 pt for diagnostic guidance | Keep controls and explanations legible without arbitrary per-screen widths. |
| Corners | Pop controls 4 pt, cards 6 pt; Retro 2 pt | Style identity without changing hit areas. |
| Source defaults | LaTeX 14 pt mono; Markdown 16 pt | Adjustable; never overwrite a saved preference. |

Overleaf Community's 12 CSS px default is not directly equivalent to AppKit points; compare rendered text rather than the numbers. Use the system sans for native controls, mono for source and the document's own type for PDF pages.

## Home and the coast

| Surface | Composition |
| --- | --- |
| Opening | Set the two-line serif heading above the entry actions. Italicise “a few words” in brass or raspberry. Reserve underlines for links. Use one frame around the text and illustration, with a single dividing rule. Below 600 pt of content width, place the coast beneath the actions. |
| Recent documents | Use 15 pt semibold serif filenames. Give location and date less emphasis. Keep the project type for folders and Overleaf accounts. Start row rules at the text column, 12 pt inset + 20 pt icon slot + 8 pt gap. Align the adjacent tool headings with the 38 pt recent header. |
| Sections | Retro uses a 1.5 pt top rule and 13 pt monospaced capitals with 1 pt tracking. Pop groups the actions in one raised panel with cyan and rose headings. At narrow widths, move the tools below recent work. Show creation first when the list is empty. |
| Panorama | Keep the tower and cottage to the right, with a paper boat in the bay. Crop around the lantern while protecting the moon, boat and shoreline. Keep the light inside the lantern. Use the same roof and rail silhouette in both styles. |
| Sidebar | Set the wordmark directly on the open sky at the left. Keep the small beam static and the wordmark clear of the boat. |
| Harbour | Frame both piers and the inlet above the drop label. When the scene cannot fit, keep the drop target at most 64 pt high and return spare space to the library list. |

Review the two themes side by side in light and dark. Check Home at 560, 640 and 1200 pt, including a shallow window. Check the sidebar and Harbour at their actual sizes. Compare a long filename, no recent documents and artwork switched off.

## Decisions and controls

| Decision | Control | Why |
| --- | --- | --- |
| Compare a small set of values or records | Directly selectable rows showing every value and its source; a consistent single-choice mark and selected surface | The evidence must be visible before selection. Do not hide alternatives in a dropdown. |
| Several independent inclusions | Checkboxes or selectable rows with checkbox marks, selected count and batch action | Each item exposes its selection state and can be selected independently. |
| Find one item in a long collection | Searchable list or picker with enough identity to distinguish results | Discovery matters more than compressing the list. |
| Compact setting, no comparison needed | Anchored menu showing the current value | Keeps a short adjustment close to its context. |
| Short contextual adjustment | Popover | Avoid leaving the task. |
| Sustained review or uncommitted draft | Modal with fixed header and action footer; scroll the content | Protect the decision and keep consequences visible. |
| System file, folder or print choice | Native macOS panel | Use the system-owned interaction. |

Preserve explicit choices when another independent choice changes. Show a blank option when appropriate. Order a review as context → alternatives → result → consequence and confirm action. Escape cancels an uncommitted choice; Return confirms only a safe, clearly indicated default. Restore focus after dismissal.

## Placement and sizing

| Scope | Placement | Reason |
| --- | --- | --- |
| Workspace primary | Trailing header | Stays beside the workspace it changes. |
| Workspace secondary | Beside primary; named menu only when needed | Frequent actions remain reachable without crowding the document. |
| Back | Leading header | Returns to the preceding surface. |
| Close / Done | Trailing header or footer | Dismissal does not imply changes were applied. |
| Confirm / Cancel | Fixed footer, Cancel immediately before the final primary action | The decision follows its evidence and remains stable. |
| Item action | In its detail or at the row's trailing edge | The target is clear and row selection remains separate. |
| Batch / recovery | With selection count / beside failure | Scope and next action are explicit. |
| Destructive action | With the affected item and consequence | Require explicit activation and confirmation when needed. |

Use one filled primary action per task. At narrow widths retain reading order, wrap status above actions and stack actions with the primary last. Use shared action rows for short forms and fixed action bars for scrollable reviews.

| Modal purpose | Preferred width |
| --- | ---: |
| Short confirmation / choice confirmation | 400 / 440 pt |
| Form / management list | 480 / 600 pt |
| Browser / split browser | 720 / 820 pt |
| Publisher browser | Up to 1360 × 900 pt; fit the available viewport |
| Document tools / Overleaf comparison | 940 / 1040 pt |

Constrain ordinary modals to 16 pt margins and Overleaf comparison to 24 pt. Align single-column dialogue titles, content and actions on a 16 pt inset, allowing space for scroll bars. Keep headers and actions visible on short windows. A multi-file review uses a sidebar at ≥820 pt. On smaller windows, use navigation suited to the number of files and keep values being compared visible. The Git comparison window remains resizable. Do not resize a modal merely because its selection or progress changes.

## Search and workspace navigation

Use [WorkspaceQueryField](Sources/Remile/App/Design/WorkspaceCommandBar.swift): leading search symbol, clear action for non-empty text, visible focus and ≥34 pt height. Search, Surf, Reference and Overleaf use 14 pt horizontal and 7 pt vertical toolbar insets and the shared [WorkspaceRule](Sources/Remile/App/Design/WorkspaceRule.swift). Keep the query and its actions reachable when space is narrow.

| Workspace | Layout and actions |
| --- | --- |
| Home | Keep Continue, Open and Search together. Emphasise the filename in Continue. Offer Take the tour in Help and the User guide. Give recent documents the wider column from 730 pt and group New document with PDF tools. See [Home and the coast](#home-and-the-coast). |
| Search | Group the query, filters, evidence and provider. Count folders beside their control. Show each passage with its verdict and location, then the assessment and source in detail. Name the provider once under Citation evidence. Keep Results available in compact preview. |
| Find evidence | Show actual stages, active provider, counts when known, elapsed time and Stop together. No decorative loading artwork. |
| Library | List folder names; show parent path for duplicate names. Each row has direct Search and a separate maintenance menu. Show the three format choices directly; Filter Reset edits the draft and Apply commits it. Index Status groups file, status and OCR action, and stacks filters or pagination on narrow widths. |
| Surf | Centre one search field above Library access and Tray. Move the query to the toolbar on submission. Give empty results the full width. Keep partial results and offer Retry. Place availability, tray actions and PDF preview beside results, with a way back in compact detail. Only a verified PDF counts as ready. |
| Publisher access | Keep Open in browser visible beside the page controls. Name temporary sessions without implying that browser sign-in is shared. |
| Surf tray | Put the count beside each heading. Centre the checkbox on the first line's capital letters, including wrapped titles. Replace progress with a tick and a short source label once verified. Keep selection, ready count, folder and Download on one line when they fit. Keep failed and unselected items after saving. Offer direct removal per row. |
| Library access | Both Surf and Tray open Settings → Surf. Keep the selected institution available during a public PDF check. Name the institution on the open action. Explain separate sign-in sessions and offer browser import if collection fails. |
| Reference | Query and Add are workspace actions; the list identifies library and count. Align Title to the leading edge and centre the other table headings, independently of value alignment; retain the sort indicator when a heading truncates. Keep the Harbour drop target and its theme-specific coastal artwork; shrink it or hide the artwork in short windows so libraries remain primary. Disable horizontal elasticity in the reference table while retaining deliberate horizontal scrolling when columns overflow. Detail belongs to the selected record, with its title prominent and Edit directly available when editable. Compact mode exposes Libraries and Details with a return to the list. |
| Reference details | Put metadata labels above their values so long titles, names and identifiers retain the full width of the inspector. Preserve inline editing and place citation-key actions with the metadata. |
| Reference paper search | Distinguish an unsuccessful search from a completed search with no matches; show the error and retry together. Expose the selected result to assistive technology. |
| Reference attachments | Show complete filenames and sizes in a scrollable selection list; keep select-all, selected count and removal visible without obscuring original-file preservation. |
| Reference review | Fix the title and actions around scrollable review or editing content. Show current and proposed metadata by field. Keep a searchable review queue beside the detail, or expose it through an All references action in compact layouts. For duplicates show base candidates, all conflicting values and sources, then merged result. Preserve explicit choices; explain collection-level merging and cross-library metadata alignment beside the relevant controls. |
| Connect libraries | Show the reMarkable source and library matches as searchable lists. In a narrow window select the source first, then show its title and a return action above the matches. Keep the connection action with the selected target and explain that records and files remain separate. |
| Overleaf home | Default to All projects and list view for new preferences; preserve saved grid choice. In narrow lists put storage status below the project name, leaving the trailing action available. Keep tag creation beside the Tags heading, including when there are no tags. Keep account and tag navigation with the catalogue, and batch actions in its toolbar. |
| Online-only storage | The single-project action affects that project. Bulk Free Up Space separates checking, selectable and unavailable copies, explains failures and unverified changes, and states that local copies move to Trash. |
| Shelter | Folder tree and one live Markdown editor share aligned headers. Centre the writing measure at up to 800 pt, retaining a 24 pt minimum inset on narrow windows. Create notes and folders in the selected folder or selected note's folder; for multiple selections use the open note's folder. New note is direct; secondary creation and refresh are grouped. Use indentation and disclosure for hierarchy. Below 560 pt of workspace height, hide optional sidebar artwork to preserve room for notes and Settings. Show move destinations as selectable paths, with search for longer lists and the chosen destination beside the action. Retain rename, Trash and recovery. Compact mode preserves the open note. |
| Extensions | Keep each service's identity, purpose and activation together. When a row is narrow, place management and activation controls below the description without hiding either. |
| Document tools | Name conversion output choices directly as One PDF and Separate PDFs. Explain how to reorder multiple files. Compression shows file sizes beside the Original / Compressed preview control, stacking them when space is limited. Reflow footer actions in narrow windows. |

## Writing and review

| Surface | Rule |
| --- | --- |
| LaTeX and Overleaf | Align Files, source and PDF/Review headers. Show the source name above the editor. Keep Files available at every width. Show References from 650 pt locally and 740 pt with Overleaf. Keep it in the menu at every width. Group sync with Compile and separate them from Export and More when space allows. Compact Source returns from a supporting pane without losing context. |
| Live collaborators | Show up to three initials beside Sync and a count for the rest. Below 850 pt, collapse multiple people to one count. Hide the control when alone. Match each cursor to its initials and briefly show the name on movement. Keep these marks outside the manuscript and Undo history. |
| Overleaf comparison | Keep This Mac on the left and Overleaf on the right. Show Conflicts only for sections that can be resolved separately. Pair the selection colour with a check mark and keep the preview separate from applying changes. |
| Overleaf review | Keep comments and changes in manuscript order. Show a reviewer menu only when there is a choice. Preserve whole conversations and keep an unsent reply visible when filters change. |
| Project navigator | Files, Groups and Outline switch content at the top; use a labelled menu only when tabs cannot fit. Filter and Add sit above the tree. Use the shared TeX file symbol for `.tex` files so file types remain recognisable. Indentation shows outline depth; the separate Trash target sits below the tree. |
| Markdown | Source and preview own their actions. A compact split names the other pane as a visible action. The outline is one navigable list, uses heading depth and has a header close action. |
| Writer | Use one document toolbar. Anchor Undo and Redo beside file actions. Put zoom and Fit beside the page count in the footer. The trailing inspector groups type, paragraph and insertion tools under short headings. Pair insertion icons with names and show both column layouts together. Preserve selection when switching panes. |
| Writing tools | Group actions under Write, References and Submit. When the segmented control cannot fit, show the categories as directly selectable rows rather than truncating names or hiding them in a menu. Use a 600 × 384 pt panel with equal action button widths. Keep each action beside its explanation, or below it when space is narrow. Review source changes before applying; show Before and After side by side or stacked, and disclose truncation. Name the removal count and Undo when reviewing unused entries. |
| Submission check | Check the original first. Keep progress and actions fixed while findings scroll. Mark failed stages in red with a text label and name stopped stages for assistive technology. After a recheck, lead with the copy verdict and keep the original result visible. Distinguish citation and cross-reference passes. A verified copy does not imply journal acceptance. |
| Review and notes | Put reply under its thread, identify the target, separate reading and sending, and keep drafts after errors. Stack composer actions when needed, keeping the submit action last. Explain that clearing manuscript questions moves the saved archive to Trash and stops a running review. Show an unknown author when a PDF annotation has no name. PDF replies are annotations; Overleaf replies use its authenticated review connection. |
| Settings | Group categories under Preferences, Workspaces and System. Below 540 pt put the section picker between Settings and Done. Omit a repeated heading. Centre labels against controls. Allow 12 pt between related switches and 8 pt between shortcut rows. List workspace shortcuts in navigation order, then Resume actions. Use rules between groups and one shared frame per section in Pop. In Surf, place Library access above OpenAlex. Explain Keychain storage and possible charges. |
| Overleaf accounts | Use a sidebar for accounts or a single picker below 640 pt of dialogue width. Keep the name, plan and Git token together. Keep the local project count beside Remove account and confirm the consequences before removal. |

Keep one active document header, fine rules between independently scrolling panes and a resize target at their boundary. Show local saving by the title, PDF controls outside the canvas and stale output explicitly. Honour Reduce Motion in panel transitions.

## Symbols

| Rule | Application |
| --- | --- |
| Original family | Draw remile's own icons on a 24-unit grid with a 1.6-unit starting stroke. File formats share a page silhouette and readable format labels. A stacked page distinguishes a LaTeX project from a `.tex` file. Keep Surf’s slim board, three distinct book spines for Reference and a single exhaust line for Shelter. |
| PDF tools | Conversion pairs a page with a forward arrow, compression uses inward arrows, and combining uses overlapping pages with a plus. Keep their baseline and stroke consistent with the document family. |
| Service identity | Overleaf uses an original botanical symbol; Copilot uses a pilot-headset motif; Obsidian retains its licensed stone; Zotero pairs a Z with a bookmark hanging from its upper stroke. Keep the service name or an accessible label. Do not copy provider marks or imply affiliation. |
| Optical balance | Compare neighbours at 13, 16, 20 and 24 pt. Use a regular 16 pt mark in a 20 pt slot, with an 8 pt gap to text. Centre service marks on the whole row. Align selection marks to the first line. Keep each toolbar and its rule continuous across a collapsed split handle. |
| Save and Export | Use the same 16 pt size and 1 pt upward offset for the paired original symbols in a 20 pt slot. Retain the 32 pt action target. |
| Text alignment | Use the four original line symbols as one family. Keep line count, spacing and stroke consistent across left, centre, right and justified alignment. |
| Custom symbol sizing | Configure EasySymbols assets at 125% of the requested point size inside the existing slot; their template guides otherwise make the visible artwork smaller than neighbouring native symbols. Do not enlarge hit areas or bitmap-scale native symbols. |
| Home and navigation | Scale artwork to 110% within its existing slot; retain spacing and hit areas. Keep compact editor and menu symbols at their own sizes. |
| Review | Use the original single comment symbol in the shared slot, with a text label or accessible name for the action. Match its visual weight to the neighbouring panel and reference controls. |
| Appearance | Use the shared source-background, sun and moon artwork with the same slot and stroke as editor actions. Keep source background and interface appearance as separate actions. |
| Use | Use icons where they aid recognition, navigation or action; remove duplicates and decoration that obscure meaning. Preserve the expressive Pop and Retro identities. Create matching symbols when needed. Icon-only controls have an accessible name, a consistent hit area and focus treatment. Never use an icon alone for warning or selection. |
| Migration target | Replace every app-controlled icon with original EasySymbols artwork in the shared family, including status and formatting controls. Use common slots and optical balance in the artwork rather than per-SF-Symbol offsets. System-owned panels retain their native controls. Existing native fallbacks are migration work, not the finished design. |
| Source and delivery | Keep original SVGs in [design/icons](design/icons); [runtime.txt](design/icons/runtime.txt) and [extra-symbols.json](design/extra-symbols.json) define the converted family. Package the generated [EasySymbols catalogue](design/RemileSymbols.xcassets) for SwiftUI and AppKit, with original SVGs as a fallback. Retain the notices for licensed artwork. |
| Conversion | Regenerate every custom symbol with [generate_symbols.py](tools/generate_symbols.py) and the approved local EasySymbols CLI. Generate all weight and scale masters for compatible strokes; use approximate scales for filled artwork. The lock and artwork check detect stale assets. Apple asset compilation validates the catalogue; optical balance still requires in-app review. |
| Verification | Review Pop and Retro in light and dark, increased contrast, actual sizes and paired opposite actions. Isolated concepts are not screenshots of the running app. |

[Workspace layout and source ownership](design/workspace.md) · [Symbols and accessibility conventions](docs/details/workspace-layout.md)
