# remile. design system

Give Home the character of a printed opening page. In the workspace, give the manuscript, PDF or evidence the most room. At a given window size, changing style should leave the next action under the pointer.

| Find a specification | Start here |
| --- | --- |
| Appearance | [Themes](#styles-and-themes) · [Colour](#colour) · [Type and spacing](#measurements-and-type) |
| Components | [Symbols](#symbols) · [Actions and menus](#decisions-and-controls) · [Progress and motion](#progress-and-motion) · [Dialogues](#placement-and-sizing) |
| Screens | [Home and the coast](#home-and-the-coast) · [Settings](#settings) · [Search and libraries](#search-and-workspace-navigation) · [Writing and review](#writing-and-review) |
| Implementation | [Source map](design/workspace.md) · [Editor completion](design/autocomplete.md) · [Verification](#verification) · [References](#references) |

## Design grammar

| Keep fixed across styles | Adapt to the style | Follow the document or user |
| --- | --- | --- |
| Reading order, focus, selection, drafts, scroll position and shortcuts | Interface face, ink, surfaces, focus treatment and corners | Editor font, text size, syntax colours, PDF pages and zoom |
| Hit areas, icon centres, tab widths, menu columns, panel boundaries and loading positions | Rule weight, shadow, heading emphasis and spinner shape | Window size, pane split, preferred colour mode and motion settings |
| Coast composition, wordmark and document names | Drawing technique, sky and reflection | Artwork visibility and the space available for content |

- Show one primary action and a clear way back. Keep workspace actions in the header, record actions with the record and batch actions beside the selected count.
- Use the shortest label that identifies the action. Explain data loss, cost, privacy and recovery beside the decision. Remove repeated headings, decorative badges and nested frames.
- Preserve keyboard focus and the draft on failure. Pair status colours with text or marks. Give icon buttons accessible names, help and visible focus. Exclude hidden panes from hit testing and accessibility navigation.

## Styles and themes

Choose a style in **Settings → Appearance**. **Color mode** independently selects System, Light or Dark. Preserve the saved choice. Migrate the former `Modern` preference to Pop. Retro is the default.

| Style | Interface type | Corners, control / panel | Distinguishing details |
| --- | --- | --- | --- |
| Retro | SF Mono 13.75 pt | 2 / 2 pt | Paper, slate and brass. Spaced capitals on Home, pixel coast and a tiled spinner. |
| Pop | SF Rounded 14 pt | 4 / 6 pt | Cobalt Home, cyan and rose group headings, gold primary action and firm edges. Use a short solid offset on raised surfaces. |
| Print | New York 14.5 pt | 2 / 0 pt | Ivory and brick red in Light, charcoal and coral in Dark. Double rules on Home, italic opening line and halftone coast. |

### Colour

Use [RemilePalette](Sources/Remile/App/Design/RemilePalette.swift) through [WorkspaceVisualTheme](Sources/Remile/App/RemileStyle.swift). Each cell gives Light / Dark in sRGB.

| Role | Retro | Pop | Print |
| --- | --- | --- | --- |
| Canvas | `#F5F0E7` / `#171F27` | `#F5F0E7` / `#191B2A` | `#F2EEE5` / `#201D1C` |
| Home | `#F5F0E7` / `#171F27` | `#3953AF` / `#23356D` | `#F2EEE5` / `#201D1C` |
| Navigation | `#E9DFD0` / `#283440` | `#FFE7A6` / `#29263A` | `#F2EEE5` / `#201D1C` |
| Toolbar | `#EEE4D5` / `#25313D` | `#F4E9D1` / `#29283B` | `#EEE8DD` / `#302A27` |
| Pane | `#E9E0D2` / `#121A21` | `#E9E8F7` / `#212339` | `#EAE4D9` / `#24201E` |
| Surface | `#FCF8F0` / `#222E39` | `#FFFAEB` / `#282A41` | `#F9F6EE` / `#282422` |
| Input | `#F8F1E4` / `#131C25` | `#FFFDF6` / `#1B1E31` | `#FFFCF5` / `#1B1817` |
| Ink | `#283541` / `#F3EADB` | `#252033` / `#FFF4E4` | `#231F1D` / `#F6EFE3` |
| Secondary ink | `#556473` / `#B5C2CC` | `#554B6A` / `#C4C6DF` | `#615853` / `#CFC2B7` |
| Accent and focus | `#805B24` / `#D6B777` | `#423897` / `#B9C9FF` | `#98372B` / `#F39783` |
| Primary fill | `#805B24` / `#D6B777` | `#FFDB64` / `#FFDB73` | `#98372B` / `#F39783` |
| Primary ink | `#FFF4DC` / `#202C35` | `#241D2E` / `#241D2E` | `#FFFBF2` / `#291913` |

Pop uses cyan `#B8E5E5` / `#9ACDD1` and rose `#F2C5D8` / `#DFAEC4` on Home. Pair both with the primary ink. Keep success, warning and deletion roles separate from the accent. Check normal text at 4.5:1 or higher against the rendered surface, including selected rows.

## Measurements and type

All interface measurements are in AppKit points unless stated otherwise. Use [RemileControl and DocumentTabMetrics](Sources/Remile/App/RemileControls.swift) for layout and [RemileType](Sources/Remile/App/RemileStyle.swift) for reading text. Size the interface faces by their capital and lowercase heights. Reserve space for the widest semibold label across the three faces.

| Element | Measurement | Alignment |
| --- | --- | --- |
| Spacing | 8 between related controls, 12 between rows, 16 section inset, 20 between Home groups | Share the leading edge and align adjacent header rules. |
| Action | Minimum 28 high, horizontal inset 10 or 6 for quiet actions | Centre icon and label together. Pop offsets standard buttons and menus by 1, primary buttons by 2. |
| Toolbar | 32 × 32 target, 20 × 20 icon slot | Keep the target when the label collapses. Centre the glyph in the slot. |
| Workspace navigation | 40 high, 4 vertical selection inset, 5 between icon and label | Centre icon-only actions. Shift a labelled group 1 pt towards the icon to balance the empty space in its slot. Collapse secondary labels first, then core labels. Keep the editor and an open library document available. |
| Command row | Insets 14 horizontal and 7 vertical, query ≥34 high | Keep the search icon leading, Clear beside entered text and a visible focus ring. |
| Document tabs | 38 high, 30 label height, 92–220 wide, inset 10, gap 4 | Truncate filenames in the middle. Preserve the selected tab and its 3 × 24 marker. |
| Headings | Page 24 in 30, dialogue 17 in 22 (Retro 16.75), section semibold | Reserve the line box before laying out following rows. Allow longer text to wrap. |
| Document names | 17 open document, 15 entry or tab, semibold serif | Keep the wordmark and filenames consistent across styles. Use quieter metadata. |
| Reading and source | Body 16, callout 15, caption 14, small text 13 | LaTeX starts at 14 mono and Markdown at 16. Preserve saved sizes and native document formatting. |
| Rules | One device pixel normally, 1 pt with Increase Contrast. Reserve 2 pt for emphasis, including Pop’s 1.5 pt stroke. | Extend structural rules through the scroll gutter. Keep adjacent rules continuous across split handles. |
| Popovers | 320 compact filters, 480 diagnostic guidance | Anchor to the trigger and constrain to the viewport. |

## Symbols

Use `SymbolIcon`, `SymbolLabel` and `RemileSymbol` for app-owned controls. Keep the regular weight and medium image scale. Compare neighbouring marks by visible area, stroke and centre at 13, 16, 20 and 24 pt.

| Use | Drawing and placement |
| --- | --- |
| Standard and secondary | 16 pt in a 20 pt slot with 8 pt to text. Detail 13 pt, menu 14 pt. Centre service marks over the row. Align a checkbox to the capital letters of the first line. |
| Original artwork | Start on a 24-unit grid with a 1.6-unit stroke. EasySymbols templates use 125% of the requested size inside the slot. Keep system symbols at native resolution. |
| Home and navigation | Scale artwork to 110% within the same slot. Use the 18 pt slim board for Surf, three book spines for Reference and a single exhaust line for Shelter. |
| File types and PDF | Share a page silhouette and readable format labels. Stack pages for a LaTeX project. Use a forward arrow for conversion, inward arrows for compression and overlapping pages with a plus for combining. |
| Save and Export | Match both at 16 pt, raised 1 pt inside a 20 pt slot and a 32 pt target. Keep the action names available. |
| Editor | Keep the same line count and stroke across the four text alignments. Use one comment mark for review. Separate the source background action from the sun and moon controls. |
| Services | Preserve the reMarkable scribble, Zotero bookmark, licensed Obsidian stone, Overleaf leaf and Copilot headset. Keep service names accessible and retain licence notices. |

Keep original SVGs in [design/icons](design/icons). [runtime.txt](design/icons/runtime.txt) and [extra-symbols.json](design/extra-symbols.json) select the family. Generate the [catalogue](design/RemileSymbols.xcassets) with [generate_symbols.py](tools/generate_symbols.py) and EasySymbols. Use all masters for compatible strokes and approximate scales for filled artwork. Keep original SVG fallbacks and native system panels. Use original EasySymbols assets for new app-owned symbols and as replacements for remaining native fallbacks. Correct optical balance in the artwork.

## Decisions and controls

| User task | Control and behaviour |
| --- | --- |
| Compare a few values | Show all values and their sources. Select a whole row, mark the choice and commit separately. Allow a blank choice where valid. |
| Include several items | Give each row a checkbox. Show the selected count with the batch action. Preserve independent choices. |
| Find one record | Searchable list or picker with enough context to tell similar names apart. |
| Adjust one value | Anchor a menu to the current value. Use a popover for a short group of related changes. |
| Review changes | Show context, alternatives, result and consequences in that order. Keep the draft in a modal until the user applies or cancels it. |
| Choose a file, folder or printer | Use the native macOS panel. |

Use the same [menu rows](Sources/Remile/App/RemileControls.swift) for buttons and [context menus](Sources/Remile/App/RemileContextMenus.swift). Right-click and Control-click inherit the active style. Align checkmarks, icons, labels, shortcuts and submenu arrows in reserved columns. Size rows at 28 high and menus at 152–480 wide. A dropdown shows up to ten rows. A context menu uses the available screen height. Scroll overflow and keep the selection in view.

For the selected workspace, use the field colour in Retro, a raised primary fill in Pop and a 12% accent tint in Print. Retain the outline and expose the selected state to assistive technology.

Keep keyboard focus distinct from selection. Escape cancels a pending choice. Return activates a safe, clearly marked default. Restore focus to the originating control on dismissal.

## Progress and motion

Use [RemileProgress](Sources/Remile/App/Design/RemileProgress.swift) next to the work it represents. Reserve the widest label and the indicator slot before work starts. Keep the label legible while the action is unavailable.

| State | Layout |
| --- | --- |
| Inline spinner | Mini 14, small 16, regular 20. Centre on a label at least 20 high with an 8 pt gap. |
| Stacked spinner | Centre above the label with an 8 pt gap. A regular indicator with one line needs 48. |
| Progress bar | Leave 8 pt between the leading label and the rail. Use an 8 pt rail for mini and small, 10 pt for regular. A regular bar with one line needs 38 pt. Fill only a measured fraction. Use stripes for unknown duration. |
| Compile | Keep the 20 pt icon slot and centre the group within 134 × 32 for Compile and Compiling. Compact width is 36. Reserve 32 × 32 for the adjacent menu or Stop action. |
| Surf | In Import PDFs replace the chevron with a mini spinner centred in its 13 pt slot. In Tray exchange the 16 pt spinner for a tick beside the source, keeping the 8 pt gap. |
| Updates and searches | Keep Check for Updates and Checking… in one frame. Show the real stage, provider, elapsed time, measured counts and Stop where available. Use tabular digits for changing counts. |
| Failure | Keep partial work. Name the affected step and put recovery beside it. Leave Stop, Retry and completion states in the same action area. |

Use [AnimationPolicy](Sources/Remile/App/AnimationPolicy.swift) for feedback (120 ms), disclosure (180 ms), navigation (220 ms) and panels (240 ms). Honour Reduce Motion and the Animations switch. Keep a static status visible when motion stops. Use `DeferredProgress` for short operations that should wait 350 ms before showing an indicator.

## Placement and sizing

| Action | Position |
| --- | --- |
| Back, Close or Done | Back leads the header. Close or Done ends the header or footer. Keep dismissal separate from applying edits. |
| Workspace actions | Primary at the trailing edge of the header, frequent secondary actions alongside it. Group infrequent actions in a named menu. |
| Cancel and confirm | Fix the footer during review. Put Cancel immediately before the final action. Stack actions with the primary last when space runs out. |
| Remove or delete | Place beside the affected item. State the consequence and ask for confirmation when necessary. |

Use [RemileDialogSize](Sources/Remile/App/RemileModal.swift). Keep the title, content and actions on a 16 pt inset, allowing for the scroll bar. Fit the window with 16 pt margins, or 24 pt for Overleaf comparison.

| Modal | Preferred size |
| --- | --- |
| Confirmation / choice | 400 / 440 wide |
| Form / management list | 480 / 600 wide |
| Browser / split browser | 720 / 820 wide |
| Document tools / Overleaf comparison | 940 / 1040 wide |
| Publisher browser | Up to 1360 × 900 within the viewport |

Scroll the body between a fixed header and footer. Wrap status above actions. Preserve size as progress or selection changes. Multi-file review uses a sidebar from 820 wide and compact navigation below it. Keep compared values visible and the Git comparison window resizable.

## Home and the coast

| Home region | Geometry and content |
| --- | --- |
| Page | Centre content up to 1120 pt wide. At window widths of 730 pt and above, use 36 pt side margins and 22 pt top and bottom margins. Below that, use 20 and 16 pt respectively. |
| Opening | At 1120 × 232, reserve 458 for text and fill the rest with artwork. Use one outer frame and one dividing rule. |
| Banner layout | Measure the width after subtracting the page margins. Below 640 pt of content width, use the compact heading and place the full-width coast beneath the actions. From 640 pt, place the coast beside the text. With 20 pt margins on each side, the switch occurs at a window width of 680 pt. |
| Short windows | In a wide window under 670 pt high, reduce the banner inset from 24 to 16 pt and the illustration’s minimum height limit from 232 to 204 pt. Compact recent rows when the content is at least 810 pt wide. |
| Heading and actions | Keep a two-line heading where it fits. Print emphasises “Across time,” in italics. Retro and Pop accent “a few words”. Keep Continue, Open and Search together. Emphasise the filename. Put Take the tour in Help and the User guide. |
| Recent documents | Give the list the wider column. Keep project type, location and date quieter than the filename. Start row rules at the text column, 40 from the edge (12 inset, 20 icon, 8 gap). |
| New document and PDF tools | Join both groups in one 210 pt panel. Align its 38 pt headers with Recent documents. Make action rows 34 pt high. Below 730 pt window width move the panel under recent work, or above an empty list. Stack the two groups below 460 pt. |

### Illustration

[CoastScene and CoastalSky](Sources/Remile/Home/CoastalSky.swift) define the framing and stars. The [drawing tool](tools/render_coast.swift) and [live view](Sources/Remile/Home/CoastIllustration.swift) use the same coordinates. Keep the horizon, cottage, tower, boat, piers and bright stars in the same places across styles. Fit each frame by cropping at a constant aspect ratio.

| Scene | Origin in drawing units | Extent | Treatment |
| --- | --- | --- | --- |
| Home | (−265, 0) | 880 × 310 | Fill the height. Keep the lantern and boat in frame. Let the beam fade across the bay. |
| Sidebar and Appearance | (−700, 0) | 1314 × 310 | Place the wordmark over open sky on the left. End the static beam before the lettering. |
| Harbour | (60, −16) | 420 × 420 | Frame both piers and the inlet above the drop label. If space runs short, return the height to the library list and keep a drop target up to 64 high. |

Light shows the sun. Dark shows the crescent, stars and beam. Start the beam at the lantern glass at (375, 89), soften its edges and reduce its intensity with distance. Keep the tower still. Print and the sidebar use a static beam. Where motion is enabled the sweep is ±2.2° over 9.6 seconds. Respect the artwork preference.

## Settings

| Area | Rule |
| --- | --- |
| Navigation | Group Preferences, Workspaces and System. Use a 176 pt sidebar. Reduce it to 142 pt below 630 pt window width. Below 540 pt replace it with a section picker between Settings and Done. Omit repeated titles. |
| Appearance | Preview each style with the actual sidebar banner. Allow at least 150 pt per preview and 10 pt between them. Stack them when they no longer fit. Give labels a minimum height of 32 pt. Mark the current style with a tick and fill. |
| Color mode | Keep the 220 pt selector beside its label or below it in narrow layouts. Preserve the separate LaTeX syntax choice. |
| Controls and shortcuts | Centre labels against controls. Allow 12 between related switches and 8 between shortcut rows. Show workspaces in navigation order, then Resume actions. Separate groups with rules. Use one frame per section in Pop. |
| Surf | Place Library access above OpenAlex. Explain separate sign-in, Keychain storage and possible charges where the choice is made. |

## Search and workspace navigation

Search, Surf, Reference and Overleaf share [WorkspaceQueryField](Sources/Remile/App/Design/WorkspaceCommandBar.swift) and [WorkspaceRule](Sources/Remile/App/Design/WorkspaceRule.swift). Keep the query and its actions reachable in a narrow window.

### Search and Surf

| Surface | Rule |
| --- | --- |
| Search | Group query, filters, evidence and provider. Count folders beside the control. Pair each passage with its verdict and location. Show the assessment and source in detail. Name the provider once under Citation evidence. Keep Results available in compact preview. |
| Library | Show parent paths for duplicate folder names. Give each folder Search and a separate maintenance menu. Expose all three format choices. Reset changes the filter draft and Apply commits it. Group file, status and OCR action in Index Status. Stack filters and pagination when necessary. |
| Surf | Centre the query over Library access and Tray, then move it to the toolbar on submission. Keep availability, tray actions and PDF preview beside results. Provide a return action in compact detail. Give empty results the full width and partial results a Retry action. |
| Access | Both Library access actions open Settings → Surf. Keep the chosen institution available during public checks and name it on the open action. Keep Open in browser beside page controls. Explain temporary sessions and offer browser import if collection fails. |
| Tray | Count items beside each heading. Align the checkbox to the first title line. Only a verified PDF is ready. Put selection, ready count, destination and Download on one line when they fit. Keep failed and unselected items after saving. Offer removal on each row. |

### Reference

| Surface | Rule |
| --- | --- |
| Catalogue | Keep query and Add in the header. Name the library and count. Align Title to the leading edge and centre the other headings. Retain the sort mark on truncation. Allow intentional horizontal scrolling without bounce. Keep Libraries, Details and a way back in compact layouts. |
| Inspector | Lead with the selected title and Edit when available. Put labels above full-width values, keep inline editing and place citation-key actions with metadata. |
| Paper search | Distinguish no matches from failure. Pair the error with Retry. Expose the selected result to assistive technology. |
| Attachments | Scroll full filenames and sizes. Keep Select all, count and removal visible. Explain what happens to original files. |
| Review | Fix title and actions around scrollable fields. Show current and proposed values together. Keep a searchable queue beside detail or use All references in compact layouts. |
| Duplicates | Show base records, conflicting values and sources, then the merged result. Preserve choices. Distinguish collection merges from metadata alignment across libraries. |
| Connect libraries | Search reMarkable sources and library matches side by side. On small screens choose a source first, then show its name and Back above the matches. Keep Connect with the target. Explain that records and files stay separate. |

### Projects, notes and tools

| Surface | Rule |
| --- | --- |
| Overleaf | Start in All projects and list view. Honour the saved grid choice. Keep accounts, tags and tag creation with the catalogue, and batch actions in its toolbar. Move storage below the name in narrow lists, leaving room for the trailing action. |
| Accounts | Switch the sidebar to a picker below 640 dialogue width. Group name, plan and Git token. Show the local project count beside Remove account and confirm the consequences. |
| Storage | Scope a row action to its project. In bulk Free Up Space distinguish pending checks, available copies and unavailable copies. Explain failed checks, unverified changes and the move to Trash. |
| Shelter | Align tree and editor headers. Centre the writing area at up to 800 wide with at least 24 inset. Preserve the open note in compact mode. Hide optional sidebar art below 560 workspace height. |
| Notes | Create in the selected folder or the selected note’s folder. For multiple selections use the open note’s folder. Keep New note direct. Group other creation and refresh actions. Indent children and retain disclosure, rename, Trash and recovery. List move paths, offer search for long lists and name the chosen path beside Move. |
| Extensions | Group identity, purpose and activation. Move controls below the description when narrow. Show installed extensions as Name (Category) with the shared extension icon. Reserve Remove for user additions. |
| PDF tools | Offer One PDF and Separate PDFs. Explain file reordering. Keep sizes beside Original / Compressed, stacking as needed. Reflow footer actions in narrow windows. |

## Writing and review

Keep one active document header, fine rules between scrolling panes and a resize target on each boundary. Put save state by the title, PDF controls outside the canvas and an explicit notice on stale output.

### Editors

| Surface | Rule |
| --- | --- |
| LaTeX and Overleaf | Align Files, source and PDF/Review headers. Show the filename above the source. Keep Files available. Show References from 650 wide locally and 740 with Overleaf. Always keep it in the menu. Group Sync with Compile and separate Export and More when space allows. Compact Source restores the editor position. |
| Project navigator | Switch Files, Groups and Outline at the top. Use a labelled menu only when tabs cannot fit. Keep Filter and Add above the tree and Trash below it. Use the TeX file symbol for `.tex` and indentation for outline depth. |
| Collaborators | Show up to three initials beside Sync and count the rest. Below 850 wide reduce multiple names to one count. Hide the control when alone. Match cursors to initials and briefly show names on movement. Keep presence outside the manuscript and Undo history. |
| Markdown | Source and preview own their actions. In compact mode name the other pane on the switch action. Give the outline one navigable list, heading indentation and a header close action. |
| Writer | Keep Undo and Redo with file actions in one toolbar. Group zoom, Fit and page count in the footer. Group inspector tools by type, paragraph and insertion. Label insertion icons, show both column layouts together and preserve selection between panes. |

### Review and submission

| Surface | Rule |
| --- | --- |
| Writing tools | Use 600 × 384 with equal action widths. Show Write, References and Submit as segments or full-width rows. Place actions beside explanations or below when narrow. |
| Proposed changes | Review Before and After side by side or stacked. Disclose truncation. Show the removal count and Undo when reviewing unused references. |
| Submission check | Check the original first. Keep progress and actions fixed while findings scroll. Pair red failed stages with text. Name stopped stages for assistive technology. Distinguish citation and cross-reference passes. |
| Submission copy | Apply selected fixes to a copy and recheck it. Lead with the copy verdict and retain the original result. Offer export or explicit application to the source after verification. Journal acceptance is a separate decision. |
| Overleaf comparison | Put This Mac on the left and Overleaf on the right. Show Conflicts for independently resolvable sections. Mark choices with colour and a tick. Separate preview from applying changes. |
| Overleaf review | Keep conversations complete and in manuscript order. Offer the reviewer menu only for multiple choices. Preserve unsent replies through filter changes. Keep Offline in the header row. When the row cannot fit, hide the disabled refresh action while offline and restore it when online. |
| Review and notes | Identify the thread above its reply. Keep sending last and retain drafts on failure. Explain that clearing manuscript questions moves the saved archive to Trash and stops a running review. Identify unnamed PDF authors as unknown. PDF replies are annotations. Overleaf replies use its authenticated review connection. |

## Verification

Use synthetic documents for captures. Check the same content and window size before and after each change of style. Compare both visible artwork and the accessibility frames of the controls.

| Check | Acceptance criteria |
| --- | --- |
| Retro, Pop and Print × Light and Dark | The same targets stay under the pointer. Type remains legible. The document, selection, saved style and separate colour preference survive reopening. |
| [Navigation](Tests/RemileTests/UI/NavigationOptics.swift) | Check all seven destinations at 560 and 1200 pt. Compare selected and idle marks to the same selection area. Allow at most 2.5 pt horizontal and 2 pt vertical displacement. Leave at least 2 pt clear around an icon alone and 4 pt around a labelled group. |
| Home at 560, 640 and 1200 wide | Check that a 640 pt window shows the coast below the actions. At 639 and 640 pt of content width, check the change from stacked to side by side in all three styles. Check a shallow window, an empty list, a long project name and artwork off. Keep the two tool groups joined and the illustration flush with the frame. |
| Sidebar, Harbour and Settings | Compare the sun, crescent, brightest stars, tower and boat at actual size. Inspect the narrow section picker, stacked style previews and selection mark. |
| Menus and keyboard | Exercise right-click, Control-click, keyboard navigation, shortcuts, submenu, scroll, Escape and focus return. Check the last action on a long menu. |
| Idle, busy, stopped and failed | Compare Compile, Import PDFs, update checks, a counted bar and an unknown duration. No movement of neighbouring actions or changes to the modal size. |
| Accessibility | Review Increase Contrast, Reduce Motion, keyboard-only use and spoken names. Inspect adjacent marks in context at normal scale. |

| Implementation check | What it covers |
| --- | --- |
| [Workspace appearance](Tests/RemileTests/WorkspaceAppearanceTests.swift) and [menu routing](Tests/RemileTests/ContextMenuRoutingTests.swift) | Preferences, geometry, focus and context actions |
| [Design checks](tools/check_design_system.sh) and [component specimens](Tests/DesignSystemChecks/main.swift) | Colour contrast, control heights and rendered states |
| [Artwork catalogue](tools/catalog_artwork.py) | Use `--check` to detect missing or stale artwork. Check the [symbol conventions](docs/details/workspace-layout.md) before changing an asset. |

## References

Use the local Interface studies for direction. Verify dimensions in the Mac app and retain remile’s own artwork and branding.

| Study | Use |
| --- | --- |
| `neo-brutalism-ui-main` and `neobrutalism-components-main` | Pop’s firm edges, grouped colours and short shadows |
| `retro-futuristic-ui-design` | Retro’s restrained materials, geometry and monospaced controls |
| `awesome-design-md/design-md/nintendo-2001/DESIGN.md` | Retro’s canvas, panels and signal colours |
| `awesome-design-md/design-md/dell-1996/DESIGN.md` | Pop’s catalogue headings and colour blocks |
| `awesome-design-md/design-md/wired/DESIGN.md` | Editorial contrast between headlines, text and metadata |
| `awesome-design-md/design-md/claude/DESIGN.md` | Relationships between serif headlines and quieter controls |

Use Open Symbols for concept studies and EasySymbols for custom assets. Review hierarchy, spacing and type with impeccable. Inspect the native window with Peekaboo. Identify test windows and design studies when sharing screenshots.
