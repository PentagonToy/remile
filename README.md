<picture>
  <source media="(prefers-color-scheme: dark)" srcset="others/brand/banners/remile_banner_dark.svg">
  <img src="others/brand/banners/remile_banner_light.svg" alt="remile. Across time, a few words find you here." width="960">
</picture>

# remile.

A local workspace for PDF, Markdown and LaTeX documents.

## Read, write and find

- **Writer** — Write paged documents, edit supported DOCX content and export a PDF copy.
- **Markdown** — Write in Edit, read the rendered document, or keep both together in Split.
- **PDF** — Read and annotate PDFs in bottom tabs, present pages in Slide View and find matching passages across your local library.
- **Surf** — Find papers online, collect available PDFs in a tray and use library access when needed. See [Surf](docs/workspace-layout.md#find-papers-with-surf).
- **LaTeX** — Edit project files with path completion, drop folders into Files and compile to PDF.
- **Overleaf** — Browse your account and download projects as needed. Edit them in the LaTeX workspace with automatic Git synchronisation in Online mode. Comments and suggestions connect separately.
- **Extensions** — Read selected reMarkable folders over SSH or import local Zotero libraries into Reference. See [setup and limits](docs/extensions.md).
- **Reference** — Keep citations and PDFs together. Review duplicates, lock citation keys and reuse attachments across matching records. See [Reference](docs/reference.md).
- **AI** — Use Apple Intelligence on your Mac or connect ChatGPT for document questions, [manuscript review](docs/manuscript-review.md), and grammar suggestions. Review LaTeX fixes from ChatGPT or GitHub Copilot.

Convert, compress, combine and export documents when you need to. Suggested source changes stay reviewable and undoable.

[Website](https://pentagontoy.github.io/remile/) · [Install & updates](docs/distribution.md) · [Changelog](CHANGELOG.md) · [Features](docs/features.md) · [AI & writing](docs/assistant.md) · [CLI](docs/cli.md) · [Brand](docs/brand.md)

## Begin with a document

Open a Markdown file or PDF, return to a recent document, or bring a LaTeX project into the workspace. Add a folder to Library when you want to find passages across your documents. Local files stay on your Mac. You choose when to use connected services.

## Install

### Homebrew

With [Homebrew](https://brew.sh) installed:

```sh
brew install --cask PentagonToy/tap/remile
```

Update with `brew upgrade --cask remile`. The cask installs the app and the `remile` CLI.

### Download

Download [remile. for Apple Silicon](https://github.com/PentagonToy/remile/releases/latest/download/remile-arm64.dmg), open the DMG, double-click **remile.app** and choose **Install**. Checksums are included with the [release](https://github.com/PentagonToy/remile/releases/latest).

### Requirements

| Component | Requirement |
| --- | --- |
| Mac | Apple Silicon, M1 or later. This release contains an arm64 build. |
| macOS | Targets macOS 14 Sonoma and later. Release validation used macOS 27 on an M1 Pro. |
| Reading, writing and local search | No AI account or TeX installation required. |
| LaTeX, optional | A local TeX installation with `latexmk`, such as MacTeX or TeX Live. |
| Overleaf, optional | Git, eligible Overleaf Git access and internet for synchronisation. Local TeX tools for PDF compilation. |
| Apple Intelligence, optional | macOS 26 or later on an eligible Mac, with Apple Intelligence enabled. |
| ChatGPT, optional | Internet and an eligible connected ChatGPT account. Account limits apply. |
| Package trust | Developer ID signed and Apple-notarised. macOS may ask you to confirm the first launch. |
| Licence | [MIT](LICENSE). Platform components, external tools and connected services retain their own terms. |

See [installation and updates](docs/distribution.md) for package details and the optional CLI setup after a DMG install.

## Demos

### Find evidence and save references

Search an indexed folder, check which passage supports a claim, and save the paper to Reference.

https://github.com/user-attachments/assets/bd806852-0bd4-44c0-bedc-321da166677d

[Search and citation evidence · MP4, 28 seconds](https://github.com/PentagonToy/remile/releases/latest/download/demo-search-and-evidence.mp4)

### Cite as you write in LaTeX

Choose a Reference library, insert a citation with completion, see the entry in the project’s BibTeX file, and accept a word suggestion with Tab.

https://github.com/user-attachments/assets/301d6827-d2c3-4b72-b2f1-1319e01ef47a

[LaTeX citations and word completion · MP4, 26 seconds](https://github.com/PentagonToy/remile/releases/latest/download/demo-latex-citations.mp4)

### Edit reading notes in Markdown

Use **Split** to edit the source beside its rendered preview, then switch to **Read**.

https://github.com/user-attachments/assets/f48412c2-8361-43cb-8dfb-abd2ef87d3e8

[Markdown editing · MP4, 15 seconds](https://github.com/PentagonToy/remile/releases/latest/download/demo-markdown.mp4)

## Development

remile. is a native Swift application. It uses Sparkle for in-app updates.

Sources live in `Sources/Remile`. `tools/prepare_app.sh` builds and packages `remile.app`. Set `REMILE_BUILD_DIRECTORY` to an external output directory. Packaged apps use Remile's public service contact for Unpaywall; set `REMILE_UNPAYWALL_CONTACT_EMAIL` to override it when packaging.

Use a full Xcode installation for XCTest. Command Line Tools alone do not include it. Run the standard tests with an external build directory:

```sh
swift test --build-system native --scratch-path /absolute/path/to/remile-tests --jobs 2
```

If Command Line Tools are selected, prefix the command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, using your Xcode installation path. This selects Xcode for that command without changing the system setting.

`Tests/RemileTests` uses isolated fixtures and imports the app module directly. Open `Package.swift` in Xcode or run the command above. Focused checks are in `tools/check_*.sh`.

See the [test map](Tests/README.md) for suite responsibilities and remaining integration fixtures. CI builds Release and runs the standard tests and SSH/ink helper checks for relevant changes. It does not sign or publish the app.

## Licence and acknowledgements

remile. source code is available under the [MIT licence](LICENSE).

The ChatGPT icon path is reused from [OpenCode](https://github.com/anomalyco/opencode) under MIT, with its original notice retained. See [third-party notices](THIRD_PARTY_NOTICES.md) for this asset, platform components, external tools and the distinction between incorporated material and development references. Apple, OpenAI, Overleaf, reMarkable and Zotero names and marks remain their owners’ property. remile. is an independent project.

[Contributing](CONTRIBUTING.md) · [Security reporting](SECURITY.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

[Performance check scope](docs/details/performance-checks.md) · [Provenance review scope](docs/details/provenance.md)
