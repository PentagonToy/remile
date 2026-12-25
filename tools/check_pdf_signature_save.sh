#!/bin/zsh
set -eu
project_directory="${0:A:h:h}"
check_directory="${1:?Provide an absolute external output directory containing signature fixtures}"
case "$check_directory" in /*) ;; *) exit 1 ;; esac
mkdir -p "$check_directory/module-cache"
{
    for source_path in "$project_directory"/Sources/Remile/**/*.swift; do
        [[ "${source_path:t}" == RemileApp.swift ]] && continue
        printf '#sourceLocation(file: "%s", line: 1)\n' "$source_path"
        cat "$source_path"
        printf '\n#sourceLocation()\n'
    done
    cat "$project_directory/Tests/PDFSignatureChecks/session.swift"
} > "$check_directory/signature-save-checks.swift"
swiftc -module-cache-path "$check_directory/module-cache" "$check_directory/signature-save-checks.swift" -o "$check_directory/signature-save-checks"
"$check_directory/signature-save-checks" "$check_directory"
result="$(pdfsig -nocert -no-ocsp "$check_directory/session-save.pdf" 2>&1)"
print -r -- "$result"
[[ "$result" == *'Signature Validation: Signature is Valid.'* ]] || exit 1
