#!/bin/zsh
set -eu
project_directory="$(cd "$(dirname "$0")/.." && pwd)"
check_directory="${1:?Provide the absolute model-check output directory}"
case "$check_directory" in /*) ;; *) print -u2 "The output directory must be absolute."; exit 1 ;; esac
[[ -f "$check_directory/threaded.pdf" ]] || { print -u2 "Run check_models.sh first."; exit 1; }
cat "$project_directory/Sources/Remile/App/AnimationPolicy.swift" \
    "$project_directory/Sources/Remile/Assistant/AssistantPassage.swift" \
    "$project_directory/Sources/Remile/Automation/PDFInspection.swift" \
    "$project_directory/Sources/Remile/PDF/PDFCitation.swift" \
    "$project_directory/Sources/Remile/PDF/PDFContentRegions.swift" \
    "$project_directory/Sources/Remile/PDF/PDFImageRegions.swift" \
    <(sed -n '/^final class HighlightOverlay/,$p' "$project_directory/Sources/Remile/Search/SearchPDFHighlights.swift") \
    "$project_directory/Sources/Remile/PDF/HighlightPalette.swift" \
    "$project_directory/Sources/Remile/PDF/PDFReplyWriter.swift" \
    "$project_directory/Sources/Remile/PDF/PDFFormPreservation.swift" \
    "$project_directory/Sources/Remile/PDF/PDFSignedAnnotations.swift" \
    "$project_directory/Sources/Remile/PDF/PDFCommentGraph.swift" \
    "$project_directory/Sources/Remile/PDF/PDFOCRLayer.swift" \
    "$project_directory/Sources/Remile/PDF/PDFPageOCR.swift" \
    "$project_directory/Sources/Remile/PDF/PDFCommentExport.swift" \
    "$project_directory/Sources/Remile/PDF/PDFNotes.swift" \
    "$project_directory/Sources/Remile/PDF/PDFSelectionText.swift" \
    "$project_directory/Sources/Remile/PDF/PDFEditing.swift" \
    "$project_directory/Sources/Remile/PDF/PDFTextReplacement.swift" \
    "$project_directory/Sources/Remile/PDF/PDFPageAssembly.swift" \
    "$project_directory/Sources/Remile/PDF/PDFPageSizing.swift" \
    <(sed '/^struct PDFProtectionButton/,$d' "$project_directory/Sources/Remile/PDF/PDFEditProtection.swift") \
    "$project_directory/Sources/Remile/PDF/PDFReadingPosition.swift" \
    "$project_directory/Sources/Remile/PDF/SearchExcerpt.swift" \
    "$project_directory/Sources/Remile/PDF/PDFDrawing.swift" \
    "$project_directory/Sources/Remile/PDF/PDFFormEdits.swift" \
    "$project_directory/Sources/Remile/PDF/PDFSession.swift" \
    "$project_directory/Tests/SessionChecks/main.swift" > "$check_directory/session-checks.swift"
swift -module-cache-path "$check_directory/module-cache" "$check_directory/session-checks.swift" "$check_directory"
