# Writer

Writer is a small page editor for letters and short documents. Open it from Home. The document fills the canvas, with a resizable inspector on the left. Its toolbar, colours, section headings and control spacing use the same styles as the other remile tools.

## Write and arrange

The inspector shows settings for the current selection. Text groups font, size, bold, italic and colour. Font names appear in their own typeface. Font, spacing and list choices use compact native menus with the current selection marked. List choices pair a short name with a marker preview. Paragraph groups alignment, spacing and lists. Line spacing defaults to 1. Lists support dots, dashes, open circles, squares, numbers and both cases of letters and Roman numerals. Enter continues the list. Enter on an empty item ends it. Lines show stroke and independent arrow ends. Tables offer rows, columns, text and border settings.

**Insert** offers Shapes, Equation, Image and Table. Choose **Shapes** to add a line or rectangle. **Equation** opens the local LaTeX editor. Double-click a rectangle or table cell to write. Use Tab and Shift-Tab to move between cells. Paste or drop an image onto the document and drag a corner to resize it. You can adjust the fill colour and opacity of a rectangle independently.

Objects move independently of body text by default. Enable Text wrap to keep body text outside an object. The body reflows when a drag ends. Narrow gaps at the margin are closed rather than filled with tiny text columns. Lock position prevents moving or resizing an object and is separate from text wrap. It still allows editing or deleting the object.

Moving an object shows guides for page margins, the centre, nearby objects and current body text rows. Hold Option to bypass snapping. Hold Shift to move on one axis or make a line horizontal or vertical when adjusting an endpoint. Guides are calculated only during a drag and never appear in exports.

In **Page**, choose paper size, orientation and one or two columns for the whole document. Text fills the left column, then the right, with a 20-point gutter. Inline images and equations fit the column width. Mixed layouts and balancing the last page are unsupported. Headers and footers take up to 200 characters on one line. The settings support Undo and carry through to DOCX and PDF.

A4 is the default. Turn on rulers to see centimetres above and to the right of the page. Select **Format** to return to text and object tools. The inspector remembers its width.

The bottom bar offers zoom from 25% to 200%. Choose **Fit** for the whole page, or **Fit height** or **Fit width** in the zoom menu. Resizing or zooming recentres the page. Editing preserves horizontal scroll position.

Colour opens four palettes and the native custom colour picker. The default is [Okabe–Ito](https://jfly.uni-koeln.de/color/). Other choices are [IBM Carbon](https://www.carbondesignsystem.com/building-blocks/data-visualization/color-palettes) and [Paul Tol Bright and Muted](https://sronpersonalpages.nl/~pault/).

## Save and export

| Action | Result |
| --- | --- |
| **Save** | Save changes to the working DOCX at its current location. A new page asks for a name once. |
| **Save As…** | Save a new editable DOCX and continue working in that file. Available in File or the Save button's context menu. |
| **Export** | Create a separate PDF or DOCX copy. Keep the working file and its unsaved state unchanged. |

PDF preserves the page layout and searchable body text. Writer's DOCX contains editable text and objects plus a verified editing snapshot. The export panel chooses the copy's format. Saving a working document uses DOCX.

DOCX files open from Home, drop targets and the document chooser. The original filename and path are retained. Opening alone does not mark a document as edited or ask for a save when closing. Recent documents identifies these files as Word documents.

Supported text-only edits to an external Word document can save in place. The original package, paragraph properties and unrelated parts are preserved. The current path is checked for external changes before writing. Edits that change paragraph structure, formatting or rich objects need a Writer DOCX copy instead. Save offers a separate name in that case. The original remains unchanged.

Supported inline images, shapes and equations use the local Word renderer and become inline images. Floating Word objects, tables, headers, footers and other unsupported layouts are rejected. A failed open keeps the current document intact. Full Word and Pages layout compatibility has not been verified.

Undo and Redo cover body edits, formatting, objects and page changes. Closing an edited document offers Save, Discard or Cancel. There is no crash recovery yet.

## Automation

The editor bridge exposes Writer as a target. Its `status` and `read` operations report the document revision, text and object metadata. Image bytes are excluded from reads. `replace` requires the revision from the latest read and replaces the body as plain text, preserving floating objects. Object creation and editing are currently GUI operations.

`writer-view [--zoom 0.25..2|--fit] [--rulers on|off] [--target UUID]` reads or changes the current view. `status` reports zoom and ruler visibility. These operations do not change the document revision or create Undo entries.

`writer-page` reads page furniture and column count. Add `--columns 1|2`, `--header`, `--footer`, `--clear-header`, `--clear-footer`, `--top-line on|off`, `--bottom-line on|off` or `--page-numbers on|off` to change it. `writer-object --id UUID` reads an object's wrap and lock state. Add `--wrap on|off` or `--lock on|off` to change it. Both commands require `--expected-sha256 HASH` from the latest `read` when editing. They share native Undo and accept `--target UUID`.

`save` writes the selected destination. An unsaved document must first be saved in Writer or exported. `export` takes a new absolute `.docx` or `.pdf` path and refuses to overwrite an existing file.

## Document limits

Writer creates its native text layout only while open. Pagination follows edits rather than a repeating timer. Limits are 40 pages, 200,000 UTF-16 text units, 100 objects and 20 images. Photos are reduced to at most 1,600 pixels per edge, with a 10 MB combined image budget. The undo history is limited to 30 groups. Undo and Redo sit in the top bar.
