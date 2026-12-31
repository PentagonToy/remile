# Document workspace

See the [design system](../DESIGN.md) for shared measurements, typography, artwork and verification.

The wide and compact compositions share the same source session and the same actions. Files navigates the project. The right pane supports the task at hand, with PDF, review, and citation evidence available beside the manuscript when the window can accommodate both.

| Layer | Owner |
| --- | --- |
| Interface style | [RemileStyle.swift](../Sources/Remile/App/RemileStyle.swift) exposes Retro, Pop and Print to SwiftUI through the appearance environment. The portable preference is independent of Color mode and the LaTeX syntax theme. |
| Colour roles | [App/Design/RemilePalette.swift](../Sources/Remile/App/Design/RemilePalette.swift) owns paired sRGB values. [RemileStyle.swift](../Sources/Remile/App/RemileStyle.swift) exposes them to SwiftUI and AppKit. |
| Dropdowns | [RemileControls.swift](../Sources/Remile/App/RemileControls.swift) owns anchored action and value menus, including keyboard navigation and selection marks. [WorkspaceCommands.swift](../Sources/Remile/App/WorkspaceCommands.swift) owns document shortcuts. |
| Workspace navigation | [WorkspaceNavigation.swift](../Sources/Remile/Home/WorkspaceNavigation.swift) owns the destination strip. [WorkspaceSwitcher.swift](../Sources/Remile/Home/WorkspaceSwitcher.swift) presents the same destinations from the editor. |
| Library commands | [WorkspaceCommandBar.swift](../Sources/Remile/App/Design/WorkspaceCommandBar.swift) owns the command row and its focusable query field. |
| Project workspace | [TeXWorkspace.swift](../Sources/Remile/LaTeX/TeXWorkspace.swift) owns the source session and presents the file navigator and supporting pane. |
| Home | [HomePanorama.swift](../Sources/Remile/Home/HomePanorama.swift) places the coast beside or below the entry actions. [HomeDashboard.swift](../Sources/Remile/Home/HomeDashboard.swift) owns recent work and document tools. |
| Surf | [SurfWorkspace.swift](../Sources/Remile/Surf/SurfWorkspace.swift) handles paper search. [SurfDownloadTrayView.swift](../Sources/Remile/Surf/SurfDownloadTrayView.swift) presents PDF status and browser import. [SurfSettings.swift](../Sources/Remile/Surf/SurfSettings.swift) owns library access and the optional OpenAlex key controls. |
| Search | [LibrarySearchView.swift](../Sources/Remile/Search/LibrarySearchView.swift) coordinates results, preview, and query submission. [SearchFilterEditor.swift](../Sources/Remile/Search/SearchFilterEditor.swift) owns the filter form and [EvidenceExcerpt.swift](../Sources/Remile/Search/EvidenceExcerpt.swift) presents a passage assessment. |
| Reference | [ReferenceWorkspace.swift](../Sources/Remile/Reference/ReferenceWorkspace.swift) owns the collection browser, catalogue, and inspector placement. [ReferencePreview.swift](../Sources/Remile/Reference/ReferencePreview.swift) owns the selected record’s attachments and editable metadata. |
| Files, groups, and outline | [TeXProjectSidebar.swift](../Sources/Remile/LaTeX/TeXProjectSidebar.swift) owns navigation within the open project. |
| Citation sources | [ReferenceEvidenceView.swift](../Sources/Remile/Reference/ReferenceEvidenceView.swift) reads the attached document and saved passages. |

## Interaction checks

- Open a project at desktop width, reveal Files, and move between source files. Resize to a single pane and reopen Files. File filtering and tree selection should remain usable.
- Compile from the source with the header button and the keyboard. Switch between PDF and Review, then return to the same source location.
- Open a cited reference beside the source, then return to the PDF. In a narrow window, close the supporting pane to return to the source.
- Check Light and Dark with all three interface styles, then Increase Contrast, Reduce Motion and keyboard-only navigation. Use synthetic content for screenshots and review checks.

- From Home, enter Search with the visible action and return through workspace navigation. Try Open and the new document actions with the artwork preference enabled and disabled.
- From Search, submit keywords with Return, open a result in a narrow window, and return using Results. Check the filter, evidence action, and indexed folders controls at both widths.
- In Reference, filter within a library, open Details, and return to the same selection. Test Libraries at compact width and resize the library and details panes at wide width.
