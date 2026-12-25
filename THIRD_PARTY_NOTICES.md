# Third-party notices

The root [MIT licence](LICENSE) covers remile. source code. It does not replace third-party copyright notices, platform licences, service terms or trademark rights.

## Incorporated material

| Material | Origin | Licence and changes |
| --- | --- | --- |
| Fixed English stopword list, `SearchLexicon.swift` | scikit-learn 1.9.1 `ENGLISH_STOP_WORDS` | BSD-3-Clause, copyright © 2007–2026 the scikit-learn developers. Additional question scaffolding words are local. No Python or scikit-learn runtime is shipped. Full notice: [SEARCH-WORDS.txt](others/licences/SEARCH-WORDS.txt), also copied into the app. |
| ChatGPT icon, `others/symbols/providers/chatgpt.svg` | [OpenCode provider icon](https://github.com/anomalyco/opencode/blob/dev/packages/ui/src/assets/icons/provider/openai.svg) | MIT, copyright © 2025 opencode. The SVG path matches the inspected upstream asset. The view box is fitted to the existing path, and the app renders it in the theme’s primary text colour. |
| Shelter rocket, `others/symbols/actions/shelter-rocket.svg` | [Phosphor Rocket via Open Symbols](https://github.com/OrchardKit/open-symbols/blob/main/phosphor/symbols/rocket.svg) | MIT, copyright © 2023 Phosphor Icons. Uses the Regular-S outline in a view box optically centred for a 20 pt slot. Full notice: [PHOSPHOR-LICENSE.txt](others/licences/PHOSPHOR-LICENSE.txt), also copied into the app. |
| Equation sigma, `others/symbols/actions/equation-sigma.svg` | [Phosphor Sigma via Open Symbols](https://github.com/OrchardKit/open-symbols/blob/main/phosphor/symbols/sigma.svg) | MIT, copyright © 2023 Phosphor Icons. Uses the Regular-S outline with an optically centred view box. The app includes the same [Phosphor notice](others/licences/PHOSPHOR-LICENSE.txt). |
| Home document format icons, `others/symbols/documents/` | [Phosphor via Open Symbols](https://github.com/OrchardKit/open-symbols/tree/main/phosphor/symbols) | MIT, copyright © 2023 Phosphor Icons. Uses the Regular-S outlines for `file-pdf`, `file-md` and `file-doc` in 20 pt slots. `file-tex` combines outlines from `file-txt` and `file-vue`. The app includes the [Phosphor licence](others/licences/PHOSPHOR-LICENSE.txt). |
| Vault stone, `others/symbols/actions/vault-stone.svg` | [Hugeicons Stone via Open Symbols](https://opensymbols.dev/hugeicons/stone) | MIT, copyright © 2025 Hugeicons. The app uses the Regular-S outline with a centred view box and theme tint. The [full MIT notice](others/licences/HUGEICONS-LICENSE.txt) is included in the app. |

The complete upstream MIT notice is retained in [CHATGPT-LICENSE.txt](others/licences/CHATGPT-LICENSE.txt) and copied into the application bundle. OpenAI owns the ChatGPT name and mark. The asset’s software licence does not grant ownership of the mark. See [OpenAI’s brand guidelines](https://openai.com/brand/). The mark uses a monochrome appearance without the app’s gold tint. Retaining the MIT notice and using monochrome rendering do not settle all trademark permission or placement requirements.

## Earlier releases

Release 0.2.2 includes `overleaf-mark.svg`, whose paths match the inspected `overleaf/overleaf` repository asset at `services/web/public/overleaf-logo.svg` (AGPL-3.0 repository). Its applicable asset licence and separate trademark permission remain unconfirmed. Release 0.2.3 replaces it with the native `leaf` SF Symbol and no longer bundles that SVG. Version 0.2.6 is the recommended download and also excludes that logo. Earlier binaries and tags remain historical artefacts and are not silently replaced. This change does not resolve permissions for earlier distributions. [Official logo policy](https://www.overleaf.com/for/partners/logos).

## Platform components and external tools

The app uses macOS frameworks and system libraries, including AppKit, SwiftUI, PDFKit, WebKit, Vision, Foundation Models, SQLite and zlib. The app bundles [Sparkle 2](https://sparkle-project.org/) for in-app updates. Its upstream licence and third-party notices are copied into the app as `Sparkle.txt`. System frameworks and [SF Symbols](https://developer.apple.com/sf-symbols/) remain subject to Apple’s applicable terms. remile. does not relicense or redistribute the macOS SDK or an SF Symbols font.

The Apple Intelligence indicator uses the operating system’s `apple.intelligence` SF Symbol through SwiftUI, rather than a bundled Apple logo file. Its SF Symbols usage restriction permits referring to Apple Intelligence and prohibits modifying the symbol. remile uses it for the Foundation Models provider and on-device fallback, not as its app icon or brand. Apple Intelligence is a trademark of Apple Inc. [Xcode and Apple SDKs Agreement, section 2.10](https://www.apple.com/legal/sla/docs/xcode.pdf) and [SF Symbols guidance](https://developer.apple.com/design/human-interface-guidelines/sf-symbols) apply. Native rendering options do not grant broader branding or marketing rights.

Git and TeX tools are invoked as external executables. The app packager does not bundle Git, TeX Live, MacTeX, latexmk, BibTeX, Biber, SyncTeX, epstopdf or Ghostscript. Those separately installed programs retain their own licences. ChatGPT and Overleaf are connected services rather than incorporated source packages.

## Development references

The inspected reference corpus informed interaction design and protocol compatibility. These references are not declared package dependencies or vendored source trees in remile.:

| Reference | Licence of inspected copy | Use recorded during development |
| --- | --- | --- |
| [Overleaf Desktop](https://github.com/eric-xw/Overleaf-Desktop) | MIT | Native Git workflow and account-storage design. |
| [overleaf-comments-export](https://github.com/Mangluu/overleaf-comments-export) | MIT | Comment endpoints and export data fields. |
| `ayakaleaf-pro-server-pro`, an Overleaf server reference | AGPL-3.0 | Project-list response fields and separation of live presence from source operations. |
| `overleaf-textarea-master` | GPL-3.0 | Source-aware prose filtering and editor behaviour. |
| [autoresearcherUI](https://github.com/Fchaubard/autoresearcherui) | MIT | Explicit review and observable progress. |
| [Obsidian GitHub Copilot](https://github.com/Pierrad/obsidian-github-copilot) | Apache-2.0 in the inspected checkout | Reviewed the editor integration and language-server lifecycle. The remile client uses GitHub’s published protocol. |

Development references are not redistribution permissions. Earlier bounded source comparisons were not a complete provenance audit and do not establish independent authorship, including for artwork or translated adaptations. Any incorporated GPL or AGPL material needs review under its actual licence.

## Optional reMarkable connection tools

The remile-authored transport invokes the Mac’s `/usr/bin/ssh` and reads selected document files from the user’s device. No OpenSSH or reMarkable device software is bundled. reMarkable documents SSH access through [Developer Mode](https://developer.remarkable.com/documentation/developer-mode). This is not an official remile integration or provider endorsement. The app does not enable developer mode, change SSH settings, install device software or write device files. It does not use reMarkable cloud tokens or cloud APIs.

Local handwriting conversion uses `rmc` 0.3.0 (MIT) and `rmscene` 0.6.1 (MIT), with Click 8.5.0 (BSD-3-Clause) and packaging 23.2 (Apache-2.0 OR BSD-2-Clause). Their unchanged notices are in [remarkable-tools notices](others/licences/remarkable-tools/README.md) and copied into the application’s Licences folder. No rMsync source is bundled.

After a separate installation action, remile downloads app-private Python 3.12.16 from [python-build-standalone](https://github.com/astral-sh/python-build-standalone) and the four pinned wheels from PyPI. [runtime.json](others/extensions/remarkable/runtime.json) records versions, origins, sizes, SHA-256 hashes and SPDX licence identifiers. The Python distribution and installed wheels retain their own licence files. Neither Python nor those wheels are included in remile release packages. Reusing an earlier private runtime preserves its original dependency notices. The current lock contains no cloud connector or HTTP client dependency.

SSH passwords are stored in a non-synchronising, device-only macOS Keychain item. Host verification remains enabled. These safeguards do not replace the owner’s authorisation or the rights attached to the documents. Developer mode has its own reset, security and support implications described by reMarkable.

## Connected services and user documents

Zotero integration is remile-authored Swift code using Zotero’s [documented local API](https://www.zotero.org/support/dev/web_api/v3/local_api). No Zotero application, SDK, citation-style bundle or translators are shipped. Zotero, reMarkable, Overleaf, OpenAI and ChatGPT names and marks belong to their respective owners. remile. is independent and is not presented as endorsed by those providers.

Software licences do not grant access to accounts, permission to use private APIs or rights to redistribute imported papers. Connected services retain their own terms. In particular, Overleaf’s [Acceptable Use Policy](https://www.overleaf.com/legal) restricts unsupported interfaces and automated access. Source synchronisation defaults to the documented Git integration. Experimental live sync uses Overleaf’s internal editor interface when enabled in Extensions. Comments and suggestions retain a separate, narrowly scoped private web-interface exception. That exception remains subject to provider terms and permission review. Earlier release binaries retain their previous behaviour. The reMarkable connection in 0.2.3 and later uses device SSH access, not cloud account access. SSH access does not grant permission to redistribute device software or imported documents. A user’s opt-in is not provider approval.

Imported PDFs, annotations, metadata and project templates retain their existing rights. Local copying, storage sharing, citation-key changes or metadata edits do not transfer copyright or make those materials MIT-licensed.

### GitHub Copilot evidence search

The extension downloads the unmodified Microsoft Copilot SDK 2.0.16 runtime for [Apple silicon](https://www.npmjs.com/package/@microsoft/copilot-sdk-darwin-arm64/v/2.0.16) or [Intel](https://www.npmjs.com/package/@microsoft/copilot-sdk-darwin-x64/v/2.0.16) directly from npm. Both packages declare the MIT licence. remile checks the pinned SHA-512 digest and keeps the package and its notices outside the app. A Swift client communicates with the [SDK runtime](https://github.com/microsoft/copilot-sdk) over standard input and output. SDK authentication is separate from language server sign-in.

### GitHub Copilot word completion

The optional extension downloads GitHub’s unmodified [Copilot Language Server 1.578.0](https://github.com/github/copilot-language-server-release/releases/tag/1.578.0) directly from GitHub after an explicit setup action. It checks the SHA-256 digest for the selected Mac architecture before unpacking. The server stays outside the remile bundle. GitHub lists the server package as MIT. Its complete [upstream MIT notice](others/licences/COPILOT-LANGUAGE-SERVER.txt) accompanies the app and downloaded runtime. The archive’s own files stay with the runtime.

GitHub Copilot uses GitHub’s device sign-in flow and published language-server protocol. While Copilot word completion is on, remile sends a bounded excerpt from the active document and its file identifier to the language server to request the current word’s completion. remile identifies the connection by its product name and uses the generic Hugeicons robot symbol for its control. The GitHub Logo Policy applies separately from the server’s software licence. [Language Server protocol](https://github.com/github/copilot-language-server-release#communication-protocol) · [Copilot terms](https://docs.github.com/en/site-policy/github-terms/github-terms-for-additional-products-and-features#github-copilot) · [Account policies](https://docs.github.com/en/copilot/how-tos/manage-your-account/manage-policies) · [GitHub Logo Policy](https://docs.github.com/en/site-policy/other-site-policies/github-logo-policy)

### Integration artwork and boundaries

| Integration | UI and implementation | Policy reference |
| --- | --- | --- |
| GitHub Copilot | Product name and Hugeicons’ `robot-01` icon. Published protocol with a separate GitHub runtime download. | [GitHub Logo Policy](https://docs.github.com/en/site-policy/other-site-policies/github-logo-policy) |
| Apple Intelligence | The native `apple.intelligence` symbol identifies inference through Apple’s Foundation Models. | [SF Symbols guidance](https://developer.apple.com/design/human-interface-guidelines/sf-symbols) |
| reMarkable | Product name and generic handwriting SF Symbol. Device SSH and separately downloaded local conversion tools. | [Developer Mode](https://developer.remarkable.com/documentation/developer-mode) |
| Zotero | Product name and a text “Z” in remile’s own typography. Authored Swift client for the documented local API. | [Zotero trademark terms](https://www.zotero.org/support/terms/trademark) |
| Overleaf | Product name and native leaf SF Symbol in current releases. Documented Git source sync. Review’s private web interface remains a separate terms question. | [Overleaf logos](https://www.overleaf.com/for/partners/logos) and [service terms](https://www.overleaf.com/legal) |

## ChatGPT account connection

remile uses the documented [Sign in with ChatGPT open-source registration flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in), with PKCE, ID-token verification, the issued client ID and explicit `chatgpt.tokens.use.direct` permission. Requests use `https://api.openai.com/v1/responses`. This is distinct from extracting another application's account session. Availability, eligible requests, account limits and provider terms still apply. The presence of an official flow is not a claim that every branding or implementation detail has been independently certified.

## Provenance review scope

The 31 October 2026 bounded comparison of current Swift sources against the inspected GPL overleaf-textarea and AGPL ayakaleaf server snapshots is recorded in [the provenance review](docs/details/provenance.md). It supplements the incorporated-material inventory above. It does not establish independent authorship or clear all historical versions. The project retains MIT while no specific incorporated copyleft component has been identified by this check. Any later finding requires component-specific attribution and licence analysis before redistribution. Changing the root licence alone would not settle trademark permissions, service terms or missing third-party notices.

From 0.2.4, Review web access is disabled until enabled in the Review panel and can be disabled there again. CLI review requests respect the same choice. Project listing and tags remain separate on-demand web reads. User consent is not provider permission.

## Hugeicons

remile uses the Regular-S outline of [robot-01](https://github.com/OrchardKit/open-symbols/blob/main/hugeicons/symbols/robot-01.svg) via Open Symbols, centred for toolbar use in `others/symbols/providers/copilot-bot.svg`.

```text
MIT License

Copyright (c) 2025 Hugeicons

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Lucide icons

remile uses the Regular-S outlines of [book-plus](https://github.com/OrchardKit/open-symbols/blob/main/lucide/symbols/book-plus.svg) and [pencil-sparkles](https://github.com/OrchardKit/open-symbols/blob/main/lucide/symbols/pencil-sparkles.svg) from Lucide via Open Symbols, centred for toolbar use.

```text
ISC License

Copyright (c) 2026 Lucide Icons and Contributors

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
```
