#!/bin/zsh
set -eu
project_directory="$(cd "$(dirname "$0")/.." && pwd)"
check_directory="${1:?Provide an absolute output directory under Agents/Repository}"
case "$check_directory" in /*) ;; *) exit 1 ;; esac
mkdir -p "$check_directory/module-cache"
cat "$project_directory/Sources/Remile/App/StorageLocation.swift" \
    "$project_directory/Sources/Remile/Search/SearchMarkdown.swift" \
    "$project_directory/Sources/Remile/Search/SearchText.swift" \
    "$project_directory/Sources/Remile/Assistant/AppleIntelligence.swift" \
    "$project_directory/Sources/Remile/Assistant/AssistantEngine.swift" \
    "$project_directory/Sources/Remile/Assistant/Prompts/AssistantPrompts.swift" \
    "$project_directory/Sources/Remile/Search/SearchExpansion.swift" \
    "$project_directory/Sources/Remile/Search/SearchLexicon.swift" \
    "$project_directory/Sources/Remile/Search/SparseSearchRanker.swift" \
    "$project_directory/Sources/Remile/Reference/ReferencePDFMetadata.swift" \
    "$project_directory/Sources/Remile/Search/LibraryIndex.swift" \
    "$project_directory/Tests/LibraryChecks/StorageFixture.swift" \
    "$project_directory/Tests/LibraryChecks/main.swift" > "$check_directory/library-checks.swift"
swift -module-cache-path "$check_directory/module-cache" "$check_directory/library-checks.swift" "$check_directory/fixtures"
