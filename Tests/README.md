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
