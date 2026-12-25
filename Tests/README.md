# Test map

Run the standard suite with a full Xcode installation and an external scratch directory:

```sh
swift test --build-system native --scratch-path /absolute/path/to/remile-tests --jobs 2
```

The Overleaf tests follow the current Git implementation:

| Suite | Purpose |
| --- | --- |
| `OverleafGitSyncTests` | Concurrent edits, interrupted uploads, recovery, file installation and scheduling |
| `OverleafSourceTests` | Unicode edits, bounded merging, file validation and exclusive writer locks |
| `OverleafReviewTests` | Comment archives, source anchors, exports, cancellation, dates and author privacy |
| `OverleafReviewAccessTests` | Default-off review access, revocation, pre-network guards and native notice layout |
| `OverleafProjectCatalogueTests` | Exact web read scope, optional tags and project grouping |
| `OverleafOnlineBarTests` | Save states, controls and light/dark layout |
| `OverleafConnectionNoticeTests` | First-use connection consent |

Optional collaboration scenarios run with `zsh tools/check_overleaf_collaboration.sh /absolute/external/test-directory`. They use temporary local Git repositories, not an Overleaf account. They cover independent paragraph edits, continued end-of-file typing alongside a separate new line, file additions and deletion, and an offline restart while another writer renames a source. Fast merge and move safety checks remain in the standard suite. For a manual hosted session, also check independent edits inside one word, incremental versions of the same tail insertion, automatic recovery after editing a conflicted source, continuous browser typing during local edits, interruption after upload and return from offline work. Preserve both writers’ source and record whether a manual action was needed.

Local Git benchmarks are opt-in through `REMILE_GIT_BENCHMARK=1`. They use temporary repositories and do not contact Overleaf. Hosted collaboration and account authentication require separate manual verification.

Other `*Checks` directories retain focused integration fixtures. Run their matching `tools/check_*.sh` entry points when changing those areas. Use `tools/check_overleaf_git.sh` for the standard Overleaf Git suites alone or `tools/check_overleaf_safety.sh` for Git, commands, login and titlebar checks together.

`LibrarySearchTests`, `DocumentAssistantTests` and `NetworkAccessTests` run with the standard suite. They use synthetic documents, temporary indexes, fixture providers and a local URL protocol. For an explicit on-device run with synthetic documents, use `zsh tools/check_reader_assistant.sh /absolute/external/test-directory --live` (or `--live-quality`) or `zsh tools/check_search_assistant.sh /absolute/external/test-directory --live`. These checks save transcripts in the chosen directory when Apple Intelligence is available.

macOS CI also runs the existing Overleaf command routing, login-form and titlebar scripts. These fixtures need no live account. Keep those checks until their distinct behaviour is covered in the standard suite.

The retired socket coordinator, packet, acknowledgement and OT replay checks have been removed with their unused implementation. Current merge and writer safety cases live in `OverleafSourceTests`. Preserve data-loss, privacy and permission cases when consolidating checks.

`NativeConnectionTests` preserves the former native-connection script fixtures as standard tests: signed identity, callback and stream failures, exact edits, collections and catalogue metadata. `check_native_connections.sh` now delegates to that suite.

## UI regression checks

Run the verifier on macOS with full Xcode. Use an external work directory:

```sh
zsh tools/check_ui_regressions.sh /absolute/external/remile-ui
```

The command uses the selected Xcode or the standard Xcode application for this process. Each run leaves a report with native captures, measurements, and test logs. The command reuses the work directory’s Swift scratch cache. Set `REMILE_UI_SCRATCH` to an external Swift scratch directory to share an existing cache.

- `captures/navigation-optics.json` measures rendered icon and text bounds in active and idle navigation. The same selection plate provides the reference in both states. Checks cover six destinations, two widths, Retro and Pop, and light and dark appearance. The centre tolerance is 2.5 pt horizontally and 2 pt vertically, with at least 2 pt of clearance for icon-only items and 4 pt for labelled items.
- `captures/native-surfaces.txt` lists platform tooltip, sheet, and alert calls by file and line. The source check flags additional calls outside the reviewed paths. Existing exceptions include startup and recovery alerts, the shared tooltip and sheet bridges, and AppKit editor controls. Review additions deliberately.
- The reMarkable and Zotero captures open the Extensions connection panels in a real test window. The tests check for attached AppKit sheets and measure the reMarkable loading indicator against the centre of its detail pane.
- `native.log` records tests for tooltips behind modals, borderless dropdowns and sheets, pressing the same dropdown trigger twice, and selectable OCR text. `design/contrast.json` and `design/control-heights.json` record contrast and shared height checks.

The standard Swift suite includes the navigation and source checks, with PNG evidence enabled by the verifier. Native fixtures run without replacing the installed app or using live accounts. The tooltip tests inspect registrations and modal suppression. Check system hover timing and the appearance of an installed release in a window session when those details change.
