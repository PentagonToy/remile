#!/bin/zsh
set -euo pipefail

project_directory="${0:A:h:h}"
output_directory="${1:?Usage: zsh tools/check_ui_regressions.sh /absolute/external/work-directory}"
case "$output_directory" in
    /*) ;;
    *) print -u2 "Use an absolute work directory."; exit 2 ;;
esac
output_directory="${output_directory:A}"
scratch_directory="${REMILE_UI_SCRATCH:-$output_directory/swift-build}"
case "$scratch_directory" in
    /*) ;;
    *) print -u2 "Use an absolute Swift scratch directory."; exit 2 ;;
esac
scratch_directory="${scratch_directory:A}"
for directory in "$output_directory" "$scratch_directory"; do
    case "$directory" in
        "$project_directory"|"$project_directory"/*)
            print -u2 "Keep generated files outside the source checkout."
            exit 2 ;;
    esac
done

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
    selected_developer="$(xcode-select -p 2>/dev/null || true)"
    if [[ -d "$selected_developer/Platforms/MacOSX.platform" ]]; then
        export DEVELOPER_DIR="$selected_developer"
    elif [[ -d /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform ]]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    else
        print -u2 "Select a full Xcode installation with DEVELOPER_DIR."
        exit 2
    fi
fi
swift_executable="$(xcrun --find swift)"
export PATH="${swift_executable:h}:$PATH"
export SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"

mkdir -p "$output_directory"
run_directory="$(mktemp -d "$output_directory/ui.XXXXXX")"
captures="$run_directory/captures"
mkdir "$captures"
cd "$project_directory"

print -r -- "UI regression report: $run_directory"
git rev-parse HEAD > "$run_directory/source-commit.txt"
if [[ -n "$(git status --porcelain)" ]]; then
    print -r -- "Includes working tree changes" >> "$run_directory/source-commit.txt"
fi

failed=0
run_check() {
    local name="$1" log="$2"
    shift 2
    if "$@" > "$log" 2>&1; then
        print -r -- "PASS  $name"
    else
        print -u2 -r -- "FAIL  $name. See $log"
        tail -n 36 "$log" >&2
        failed=1
    fi
}

export REMILE_SETTINGS_CAPTURES="$captures"
export REMILE_UNUSED_REVIEW_CAPTURE="$captures"
filter='UIRegressionTests|ExtensionPanelTests|RemileSheetTests|WorkspaceAppearanceTests/test(ModalSuppressesNativeTooltipsBehindIt|DropdownTriggerDismissesOnceAndOutsideClickPassesThrough|TabsAndHomeBannerKeepTheirGeometryAcrossThemes|CompileControlKeepsItsSizeAcrossThemesAndStates|LibraryDialogFitsCompactWindowsInEveryAppearance|AttachmentReviewFitsBothThemesAndWindowSizes)|TeXUsageReviewTests/testCleanupActionsRenderInWritingTools|SearchIndexUpdateTests/testOCRSavesOriginalScansAndUpdatesSearch'
filter+='|TeXProjectInputTests/test(ScrollableCitationPanelShowsWholeRowsAsSelectionMoves|CitationPanelClosesWhenEditorIsHiddenOrCovered|CitationsCloseAcrossWorkspaceNavigation)'
filter+='|ContextMenuRoutingTests'
run_check "AppKit surfaces, navigation optics, and workflow fixtures" "$run_directory/native.log" \
    swift test --build-system native --scratch-path "$scratch_directory" --jobs 2 --filter "$filter"
run_check "Shared control heights and contrast" "$run_directory/design.log" \
    zsh tools/check_design_system.sh "$run_directory/design"

for evidence in "$captures/navigation-optics.json" "$captures/native-surfaces.txt" \
                "$captures/writing-tools-pop-dark.png" "$captures/remarkable-loading-560.png" \
                "$captures/zotero-connection-560.png" "$captures/citations-retro-dark.png" \
                "$captures/attachment-review-pop-dark-1200.png" \
                "$run_directory/design/contrast.json"; do
    if [[ ! -s "$evidence" ]]; then
        print -u2 -r -- "Missing evidence: $evidence"
        failed=1
    fi
done
exit "$failed"
