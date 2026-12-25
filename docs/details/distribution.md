# Installation and updates

remile. targets macOS 14 and later. The published DMG contains an Apple Silicon app and its [CLI](../cli.md).

## Install

Download the DMG from [GitHub releases](https://github.com/PentagonToy/remile/releases), open it, double-click **remile.app** and choose **Install**. Alternatively, use the [Homebrew tap](https://github.com/PentagonToy/homebrew-tap):

```sh
brew install --cask PentagonToy/tap/remile
brew upgrade --cask remile
```

Official release apps and DMGs are Developer ID signed and Apple-notarised. Homebrew verifies the DMG checksum and installs the app and CLI. It does not bypass macOS security checks.

## Updates

Choose **remile. → Check for Updates** or check from **Settings → Appearance**. Builds configured with the signed update feed show release notes and can install from inside remile. Other builds link to the matching download. Checks send no document content or account credentials. Use Homebrew to update a cask installation, or open a downloaded DMG and choose **Install**.

## Build and package

`VERSION` supplies the package version. Set `REMILE_BUILD_DIRECTORY` to an external output directory and run `tools/prepare_app.sh` to build the app with its artwork, licences and CLI. The default signature is ad hoc when no local certificate is configured. `REMILE_SIGN_IDENTITY` selects a Developer ID identity with hardened runtime and timestamp. Notarisation and stapling are separate operations.

Run `tools/prepare_dmg.sh /absolute/remile.app /absolute/output` to create `remile-VERSION-ARCH.dmg`, `SHA256SUMS` and a draft Homebrew cask. The installer opens with a single remile.app icon on a paper background. Keep the tested source commit, app version and `vVERSION` release tag aligned. Publish the matching DMG and checksum, then update the tap with that checksum. Upload a byte-identical copy as `remile-arm64.dmg` for the website’s latest-release link.

For a local development build, `REMILE_SIGN_IDENTITY=-` selects ad-hoc signing. Keep signing private keys in macOS Keychain.

## Prepare a signed update feed

For the first release with in-app updates, create a dedicated Sparkle signing key in Keychain with Sparkle’s `generate_keys --account remile`. Keep that key for subsequent releases. Pass the corresponding public key as `REMILE_SPARKLE_PUBLIC_KEY` when running `tools/prepare_app.sh` with the Developer ID identity. Builds without a public key use the GitHub download link.

After signing, notarising and stapling the final DMG, put it in a clean distribution directory with an optional same-stem Markdown release-notes file. Use the `generate_appcast` tool in the SwiftPM scratch directory under `artifacts/sparkle/Sparkle/bin/`. `tools/prepare_app.sh` keeps the internal build number increasing across the version reset. Set `VERSION` below to the release version and replace the two example paths. Prepare the feed from the versioned DMG before adding the website download copy.

```sh
VERSION=0.1.0
/path/to/generate_appcast --account remile --maximum-deltas 0 --embed-release-notes \
  --download-url-prefix "https://github.com/PentagonToy/remile/releases/download/v${VERSION}/" \
  /absolute/distribution
```

Upload `appcast.xml` with the DMG and checksum to the stable GitHub release. The app reads the feed from the latest stable release. Keep the final DMG bytes unchanged after generating the feed. Homebrew installations continue to use `brew upgrade --cask remile`.
