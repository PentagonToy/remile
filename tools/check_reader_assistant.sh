#!/bin/zsh
set -euo pipefail
project_directory="${0:A:h:h}"
check_directory="${1:?Provide an absolute external output directory}"
mode="${2:-}"
case "$check_directory" in /*) ;; *) exit 1 ;; esac
case "$mode" in ''|--live|--live-quality) ;; *) print -u2 "Unknown Ask check mode: $mode"; exit 1 ;; esac
case "$check_directory" in "$project_directory"|"$project_directory"/*) exit 1 ;; esac
cd "$project_directory"
export REMILE_READER_ASK_CHECK="$mode"
export REMILE_ASK_CHECK_OUTPUT="$check_directory"
swift test --build-system native --scratch-path "$check_directory/swift-build" --jobs 2 --filter 'DocumentAssistantTests.test(PDFRetrievalRespectsSelectionPermissionsAndCancellation|EvidenceCitationsAndQuestionRouting|RetentionAndScopedHistoryRoundTrip|ProviderRoutingUsesTheSameEvidenceAndHonorsBudgets|LiveReaderAsk)'
