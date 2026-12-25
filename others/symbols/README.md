# Interface symbols

Use the Ask bubble (`text.bubble`) and Reference books (`books.vertical`) as the visual reference for toolbar weight and scale. The [runtime catalogue](system-symbols.json) lists native names and source files. The [guide illustrations](guide/README.md) and [reference artwork](reference/README.md) have their own mappings.

## Sizes and alignment

Use [`SymbolIcon` and `SymbolLabel`](../../Sources/Remile/App/RemileControls.swift) for app-owned controls. The defaults are 16 pt, regular weight, medium scale and monochrome rendering, centred in a 20 × 20 pt slot. Toolbar targets are 32 × 32 pt with 8 pt gaps where the shared spacing applies. Use 13 pt for secondary marks such as disclosure chevrons, 14 pt for app-supplied AppKit menu icons, 22 pt in a 28 pt slot for feature glyphs, and 32 pt in a 44 pt slot for empty states.

Compare the icon with its neighbours at actual display size in light and dark appearances. Use the outer bounds and the distribution of visible strokes to judge alignment. A shaft, badge or accent can shift the apparent centre of a geometrically centred glyph. Try a 0.5 pt adjustment and check the whole row. Apply any correction to the glyph before framing the control so the click target and focus placement stay stable. Negative Y moves a glyph up. Prefer a simpler symbol when it still communicates the action or state.

| Use | Native symbol | Rendering and decision |
| --- | --- | --- |
| Ask and Reference | `text.bubble`, `books.vertical` | 16 pt, no offset. Use `text.bubble.fill` for the active Ask state. |
| Document Export in LaTeX, Overleaf, Markdown and Writer | `square.and.arrow.up` | 17 pt, Y −1 pt. LaTeX and Overleaf use a plain button-style SwiftUI `Menu` label to preserve both the glyph and the 32 pt target. |
| Secondary Export in PDF, Reference and Review | `square.and.arrow.up` | Keep the local menu sizing. The 17 pt adjustment applies to the shared document toolbar action. |
| Save in Writer | `square.and.arrow.down` | 15 pt, Y −1.5 pt. |
| Highlight in PDF and Search | `highlighter` | 16 pt, Y −0.5 pt for the action button. |
| Draw in PDF | `pencil.line` | 16 pt, Y −1 pt for the ink glyph in the toolbar. Shapes use their own centred symbols. The adjacent `chevron.down` is 13 pt. |
| Overleaf sync menu | `icloud`, `checkmark.icloud`, `icloud.slash` | 16 pt, no offset. Use the outline for waiting or unconfirmed, check for confirmed and slash for offline or local-only. A plain button-style menu preserves the full outlines and full target. Keep the circular arrows for active sync and the warning icon for review or errors. |
| Compile status | `circle.dashed`, `checkmark.circle.fill`, `exclamationmark.circle.fill` | The dashed ring means the PDF needs compiling, the green check means it matches the source, and the 13 pt warning button opens compile errors. The dashed ring is a static 16 pt status mark with a help tip and accessibility label. |
| Reference metadata update and attachment removal | `arrow.clockwise`, `minus.circle` | 14 pt AppKit menu icons. The minus means unlink the attachment. Trash has a separate meaning. |
| Show storage in Finder | `folder` | 16 pt. Use the same folder metaphor as other Finder entry points. |

Keep symbols with distinct jobs recognisable. Search and Find evidence use the magnifier and sparkle magnifier. Edit, freehand drawing and highlighting use the square-and-pencil, pencil-and-line and highlighter. Keep branded provider artwork with its integration.

## Reviewing an icon change

1. Check the symbol in SF Symbols.app against the deployment target in [Package.swift](../../Package.swift). Review normal, selected, disabled and warning states wherever the control uses them.
2. Compare the full toolbar in regular and narrow layouts. Native menus can change the painted size of a glyph, so check the menu in context and verify the actual target, keyboard access, accessibility name and tooltip.
3. If runtime symbol names change, regenerate the catalogue with `python3 tools/catalog_artwork.py` from the repository root. Check the [guide mapping](guide/native-map.json) when the documented control also changes.
4. Run `python3 repository/ux/pipeline.py /absolute/path/to/evidence --capture` in the local development setup. Inspect the captured light and dark toolbars at 560 and 1200 pt. Keep generated evidence outside the checkout.

The design review covered 138 symbols at 13, 14, 16 and 17 pt, including status and empty-state glyphs. The 36 individual comparisons informed the adjustments above. The workspace fixtures covered common toolbar states. Use a fixture or the installed app for additional account-dependent states.

[Apple Icons](https://developer.apple.com/design/human-interface-guidelines/icons) · [Apple SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols/) · [Apple Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars)
