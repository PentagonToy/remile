# remile. design system

## Overview

remile is a native macOS workspace for finding, reading, and writing research documents. Keep the active manuscript or PDF as the largest working surface. The writing workspace supports three arrangements.

| Arrangement | When it serves the task | Composition |
| --- | --- | --- |
| Writing and review | Compare source with its compiled PDF or inspect a collaborator’s comment | Manuscript in the main pane, optional files on the left, and a single working pane on the right |
| Compact writing | Keep the cursor and the surrounding text visible | Full-width source with inline completion, and one-click access to files, PDF, and review |
| Citation evidence | Check the source behind a citation | Manuscript stays in view while the supporting reference opens in the working pane |

The Cursor design analysis informed the editorial rhythm, flat layers, and emphasis on the working surface. remile uses its own paper, slate, and brass palette and native macOS interaction patterns. The lighthouse and wordmark belong to remile.

## Interface styles

Choose **Retro** or **Pop** in **Settings → Appearance**. Both styles follow the separate **Color mode** setting and support System, Light, and Dark. Changing the interface style updates the shell without reopening the document. The source editor’s syntax theme remains a LaTeX preference.

Pop uses paper and ink in workspaces, with a cobalt Home backdrop and solid colour for key actions and section headings. Hard edges and short, unblurred offsets distinguish raised surfaces from the reading and writing area. Retro uses warmer frames, nearly square controls, boxed tabs and monospaced command labels. Its Home coast retains the pixel illustration and the animated night beam follows the animation preference, window activity and Reduce Motion.

## Colour

| Role | Light | Dark | Use |
| --- | --- | --- | --- |
| Canvas | `#F5F0E7` | `#171F27` | Primary document and working area |
| Surface | `#FCF8F0` | `#222E39` | Inset controls and content requiring separation |
| Sidebar | `#E9E0D2` | `#121A21` | Navigation and supporting panels |
| Header | `#EDE5D8` | `#1D2730` | Continuous workspace and document chrome |
| Ink | `#283541` | `#F3EADB` | Normal text |
| Secondary ink | `#556473` | `#B5C2CC` | Metadata and supporting labels |
| Brass | `#805B24` | `#D6B777` | Primary action, selection, and keyboard focus |
| On brass | `#FFF4DC` | `#202C35` | Text over a solid brass control |
| Source blue | `#293F94` | `#A7C9F0` | Source links and LaTeX citation keys and cross-reference targets |
| Success | `#3B7059` | `#87AD99` | Confirmed sync and successful validation |
| Warning | `#9E541F` | `#D4945C` | Work requiring attention |
| Destructive | `#B03838` | `#E87A75` | Rejection, deletion, and failure |

The shared ink and accent retain their meaning across both interface styles. The Retro and Pop shell surfaces are paired separately. The palette pairs are implemented in [RemilePalette.swift](Sources/Remile/App/Design/RemilePalette.swift). Keep brand artwork in its original colours. Use at least 4.5:1 for ordinary text against the surface that contains it. Give important states a label or symbol as well as a colour.

## Typography and density

Use the system sans for native controls, the system mono for source, and the document’s own type for PDF pages. Use the existing serif wordmark and editorial display titles to bring warmth to Home. Fit text before adding a second navigation row. Use the shared toolbar hit areas and the existing scalable editor type controls.

## Home and the lighthouse

Home opens with “Across time, a few words find you here.” beside the coast illustration. Pop uses a vector print with angular rock faces and flat colour. Retro draws the coast with pixel clusters for rocks, lantern panes and waves. **Continue** puts the file type icon and name on one line. **Open document…** leads on first use beside **Search library**. Recent documents takes the larger column, with document creation and PDF actions grouped in the other column. On shorter windows the panorama and recent rows take less vertical space. On narrow windows the illustration and lists stack.

The local Arc and Apple studies informed the framed illustration and the spacing around the main actions. Basecamp’s left-aligned groupings informed the working area below the illustration.

## Search and Reference

The global strip marks the active workspace. A second row contains controls for that workspace. Search puts the query beside **Find evidence**, with filters and the provider in reach. Query fields use a firm outline in Pop and a square inset edge in Retro, from the library and file filters to Find in document and Find in this PDF. The result list shows match counts, order, locations and short verdicts. The selected assessment and original passage sit above the document preview beside the save or cite action. Explain unavailable evidence at its button. Index status and settings use the footer. The compact PDF or Markdown preview has a **Results** button.

Reference uses the command row for filtering and adding records. The list identifies its library or collection and the number of visible records. **Details** toggles the inspector. In a compact window, **Libraries** opens the same collection browser and **Details** opens a full-width inspector with a return action. Linear’s grouped controls and Raycast’s separation of the query from the results informed the two approaches.

Harbour gives the drop instruction its own strip in both styles. Pop frames the vector illustration with a firm edge and a short offset. Retro keeps the pixel composition with its two breakwaters and bollards. The editor sidebar has a separate pixel rendition of its own banner. The Harbour drop target stays available when workspace artwork is off.

## Shelter

Shelter puts the vault’s folder tree beside a single live Markdown editor, with one rule between them and both headers aligned. Group refresh, new folder, and new note in the tree header. Markdown syntax is visible where the user is editing. The rest of the page shows typographic structure and rendered maths. Pop uses a quiet selection tint. Retro frames the selected row and uses the same monospaced controls as the other workspaces. In a narrow window the tree covers the editor without losing the open note’s position. A centred Phosphor rocket identifies Shelter in navigation, the tour, and the guide.

## Review, settings and guidance

PDF Notes and Overleaf Review place the reply field under its thread. Both use a labelled reply arrow and the same composer controls. PDF replies are annotations in the document. Overleaf replies use the authenticated project review connection. Keep reading actions distinct from sending, show the target thread and retain the draft on errors.

Settings presents workspace pages in a visible sidebar. Show short lists of common choices, including interface style, paper size and AI provider, alongside the setting they affect. Use the guide for short instructions that work offline. Link out for full documentation and account actions.

## Layout and interaction

- Give the active document a single header. Keep project identity, file location, and the primary action visible. Put secondary project actions in the editor menu.
- Make files available from the header at every width. In a wide window the tree can remain open beside the manuscript. In a narrow window open the same tree on demand, with the current folder and selection intact.
- Use one supporting pane for PDF, review, or evidence. Preserve source, selection, and PDF position when changing what the pane shows.
- At compact widths, give the selected surface the available width. Anchor citation completion to the source caret and include the full title and citation metadata in the row help.
- Lead the source pane with file tabs. Pop underlines the active file in yellow. Retro uses monospaced labels and frames the active file. Give LaTeX commands a distinct accent and use blue or teal for citation keys and cross-reference targets, and delimiters in secondary ink. Keep headings, captions and variables in the normal source ink. In citation completion, show the query above title and author rows, with keyboard shortcuts along the foot of the panel.
- Use a fine rule under the main header and between independently scrolling panes. Keep the resize target at the meeting edge. Increase Contrast strengthens the rule. Use spacing and tone within each pane.
- Use the shared action, segmented, switch and menu controls for app-owned panels and toolbars. Pop uses firm edges, restrained paper tones and short, unblurred offsets on raised controls. Retro uses monospaced labels, near-square frames and an anchored rectangular list for value choices. Both styles use visible focus edges, rectangular switches and compact selection marks. Keep keyboard navigation and a visible mark for the selected value. Context menus, dialog controls and specialised macOS controls use platform behaviour.
- Keep each action label on one line. Give actions room for their full label by stacking the buttons or moving a secondary action into the menu when the available width is narrow.
- Align the Files, source, and PDF or Review headers across the editor. Mark keyboard focus on the upper edge of a toolbar and leave tab selection within the tab. Put page controls and any stale-output notice outside the PDF canvas. Show local document saving beside the title. In Overleaf, place the sync menu beside **Compile** and use a short status label when the connection or a change needs attention. In Markdown, keep source and preview actions with their respective pane. In Writer, use adjacent Format and Page tabs to keep the inspector's two roles visible.
- Use the existing short panel transitions and honour Reduce Motion.

## Symbols

Use the shared native symbol renderer and existing product artwork. The Lucide, Tabler, and Phosphor examples in Open Symbols informed the review of panel, filter, and search glyphs. Use the same optical weight and slot across neighbouring tools, and introduce an external asset when it provides a distinct action that the existing set cannot convey.

[Workspace layout and source ownership](design/workspace.md) · [Symbols and accessibility conventions](docs/details/workspace-layout.md)
