#!/bin/zsh
# Explicit native build entry point; do not run without a requested build.
set -euo pipefail
source_directory="${0:A:h:h}"
output_directory="${REMILE_BUILD_DIRECTORY:-/Volumes/PentagonToy/Workspace/Agents/Repository/remile/local-build}"
case "$output_directory" in /*) ;; *) print -u2 "Use an absolute output directory."; exit 1 ;; esac
mkdir -p "$output_directory"
cd "$source_directory"
version="$(cat VERSION)"
[[ "$version" =~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-beta\.([1-9][0-9]*))?$' ]] || { print -u2 'Use a numeric release version or beta.N.'; exit 1; }
bundle_version="${version%%-*}"
release_numbers=("${(@s:.:)bundle_version}")
build_suffix=999
if [[ "$version" == *-beta.* ]]; then
    build_suffix="${version##*-beta.}"
    (( build_suffix < 999 )) || { print -u2 'Beta build number is too large.'; exit 1; }
fi
# Keep Sparkle builds increasing after the public version reset.
build_number=$(( 304000 + (release_numbers[1] * 10000 + release_numbers[2] * 100 + release_numbers[3]) * 1000 + build_suffix ))
# These releases were reissued under the same public version.
if [[ "$version" == 0.1.0 || "$version" == 0.1.1 || "$version" == 0.1.2 ]]; then
    build_number=$(( build_number + 1 ))
fi
sparkle_public_key="${REMILE_SPARKLE_PUBLIC_KEY:-}"
if [[ -n "$sparkle_public_key" && ! "$sparkle_public_key" =~ '^[A-Za-z0-9+/]{43}=$' ]]; then
    print -u2 'Supply a base64 Sparkle public key.'
    exit 1
fi
python3 tools/catalog_artwork.py --check
swift build --build-system native --scratch-path "$output_directory/swift-build" -c release --product Remile
binary_directory="$(swift build --build-system native --scratch-path "$output_directory/swift-build" -c release --show-bin-path)"
application="$output_directory/remile.app"
mkdir -p "$application/Contents/MacOS" "$application/Contents/Resources"
xcrun actool --compile "$application/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
    --output-format human-readable-text --warnings --notices design/RemileSymbols.xcassets
mkdir -p "$application/Contents/Resources/Brand"
artwork=(others/brand/scenes/*.{jpg,png} others/brand/{icons,banners,wordmarks,scenes}/*.svg(N) others/symbols/{actions,documents,providers,reference}/*.svg(N))
cp "${artwork[@]}" "$application/Contents/Resources/Brand/"
mkdir -p "$application/Contents/Resources/RemileIcons"
while IFS= read -r icon; do
    [[ -z "$icon" ]] && continue
    cp "design/icons/$icon.svg" "$application/Contents/Resources/RemileIcons/"
done < design/icons/runtime.txt
mkdir -p "$application/Contents/Resources/Templates/Help"
cp others/templates/help/bubble.json "$application/Contents/Resources/Templates/Help/"
mkdir -p "$application/Contents/Resources/Templates/Review"
cp others/templates/review/criteria.json others/templates/review/question-style.md "$application/Contents/Resources/Templates/Review/"
cp others/licences/CHATGPT-LICENSE.txt "$application/Contents/Resources/Brand/"
mkdir -p "$application/Contents/Resources/Licences"
cp LICENSE "$application/Contents/Resources/Licences/Remile-MIT.txt"
cp THIRD_PARTY_NOTICES.md "$application/Contents/Resources/Licences/"
cp -R others/licences/remarkable-tools "$application/Contents/Resources/Licences/"
cp others/licences/SEARCH-WORDS.txt "$application/Contents/Resources/Licences/"
cp others/licences/HUGEICONS-LICENSE.txt "$application/Contents/Resources/Licences/"
cp others/licences/PHOSPHOR-LICENSE.txt "$application/Contents/Resources/Licences/"
cp others/licences/COPILOT-LANGUAGE-SERVER.txt "$application/Contents/Resources/Licences/"
cp "$binary_directory/Remile" "$application/Contents/MacOS/Remile"
framework="$application/Contents/Frameworks/Sparkle.framework"
mkdir -p "$application/Contents/Frameworks"
rm -rf -- "$framework"
ditto "$binary_directory/Sparkle.framework" "$framework"
sparkle_tools="$output_directory/swift-build/artifacts/sparkle/Sparkle"
cp "$sparkle_tools/LICENSE" "$application/Contents/Resources/Licences/Sparkle.txt"
executable="$application/Contents/MacOS/Remile"
if ! otool -l "$executable" | awk '/path @executable_path\/\.\.\/Frameworks \(offset/ { found = 1 } END { exit !found }'; then
    install_name_tool -add_rpath '@executable_path/../Frameworks' "$executable"
fi
swift tools/render_icons.swift others/brand/icons/remile_icon_light_rounded.svg "$output_directory/Remile.iconset"
iconutil -c icns "$output_directory/Remile.iconset" -o "$application/Contents/Resources/Remile.icns"
cat > "$application/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.remile.app</string>
<key>CFBundleName</key><string>remile.</string>
<key>CFBundleDisplayName</key><string>remile.</string>
<key>CFBundleExecutable</key><string>Remile</string>
<key>CFBundleIconFile</key><string>Remile.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$bundle_version</string>
<key>RemileDisplayVersion</key><string>$version</string>
<key>CFBundleVersion</key><string>$build_number</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSAppTransportSecurity</key><dict>
<key>NSExceptionDomains</key><dict>
<key>127.0.0.1</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
</dict></dict>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>local.remile.pdf-page</string>
<key>UTTypeDescription</key><string>remile. page position</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict><dict>
<key>UTTypeIdentifier</key><string>local.remile.tex-items</string>
<key>UTTypeDescription</key><string>remile. source file reference</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict><dict>
<key>UTTypeIdentifier</key><string>local.remile.shelter-item</string>
<key>UTTypeDescription</key><string>remile. Shelter selection</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict><dict>
<key>UTTypeIdentifier</key><string>local.remile.overleaf-clipboard</string>
<key>UTTypeDescription</key><string>remile. Overleaf project selection</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict><dict>
<key>UTTypeIdentifier</key><string>local.remile.overleaf-project-drag</string>
<key>UTTypeDescription</key><string>remile. Overleaf project drag</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict></array>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>PDF, Markdown, LaTeX and Word documents</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>com.adobe.pdf</string><string>net.daringfireball.markdown</string><string>org.tug.tex</string><string>public.plain-text</string><string>org.openxmlformats.wordprocessingml.document</string></array>
</dict></array>
</dict></plist>
PLIST
unpaywall_contact="${REMILE_UNPAYWALL_CONTACT_EMAIL:-pentagontoy@gmail.com}"
plutil -insert RemileUnpaywallContactEmail -string "$unpaywall_contact" "$application/Contents/Info.plist"
if [[ -n "$sparkle_public_key" ]]; then
    plist="$application/Contents/Info.plist"
    plutil -insert SUFeedURL -string 'https://github.com/PentagonToy/remile/releases/latest/download/appcast.xml' "$plist"
    plutil -insert SUPublicEDKey -string "$sparkle_public_key" "$plist"
    plutil -insert SUEnableAutomaticChecks -bool NO "$plist"
    plutil -insert SUAllowsAutomaticUpdates -bool NO "$plist"
    plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$plist"
    plutil -insert SURequireSignedFeed -bool YES "$plist"
    plutil -insert SURequireFeedBundleIdentifier -bool YES "$plist"
fi
mkdir -p "$application/Contents/Resources/Extensions/reMarkable"
cp others/extensions/remarkable/ink.py others/extensions/remarkable/ssh.py others/extensions/remarkable/runtime.json "$application/Contents/Resources/Extensions/reMarkable/"
mkdir -p "$application/Contents/Resources/CLI"
cp tools/bundled_cli "$application/Contents/Resources/CLI/remile"
chmod +x "$application/Contents/Resources/CLI/remile"
signing_identity="${REMILE_SIGN_IDENTITY:-}"
local_signing=false
local_identity="$HOME/Library/Application Support/PentagonToy/Development/signing-identity"
if [[ -z "$signing_identity" && -f "$local_identity" ]]; then
    signing_identity="$(<"$local_identity")"
    local_signing=true
fi
if [[ -z "$signing_identity" ]]; then signing_identity="-"; fi
sign_options=()
if [[ "$signing_identity" != "-" ]] && ! $local_signing; then
    sign_options=(--options runtime --timestamp)
fi
sparkle_version="$framework/Versions/Current"
for item in "$sparkle_version/Autoupdate" "$sparkle_version/Updater.app" "$sparkle_version"/XPCServices/*.xpc "$sparkle_version"; do
    codesign --force "${sign_options[@]}" --sign "$signing_identity" "$item"
done
codesign --force "${sign_options[@]}" --sign "$signing_identity" "$application"
print "$application"
