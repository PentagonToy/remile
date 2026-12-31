#!/usr/bin/env bash
set -euo pipefail

# A tag may arrive at the same time as its main push. Wait for that exact
# commit's main run, but fall back to running the full checks on uncertainty.
missing=0
for ((attempt = 0; attempt < 80; attempt++)); do
  if ! runs=$(gh run list --repo "$GITHUB_REPOSITORY" --workflow swift.yml \
      --branch main --event push --commit "$GITHUB_SHA" --limit 10 \
      --json status,conclusion,headSha,headBranch,event); then
    echo 'Could not check the main run; running all checks.'
    break
  fi

  if ! state=$(jq -er '
    [ .[] | select(.headSha == env.GITHUB_SHA and .headBranch == "main" and .event == "push") ]
    | .[0]
    | if . == null then "missing"
      elif .status == "completed" and .conclusion == "success" then "success"
      elif .status == "completed" then "failed"
      else "running" end
  ' <<< "$runs"); then
    echo 'Could not interpret the main run; running all checks.'
    break
  fi

  case "$state" in
    success)
      echo "Successful main checks found for $GITHUB_SHA."
      echo 'reuse=true' >> "$GITHUB_OUTPUT"
      exit 0
      ;;
    failed)
      echo 'The main run did not succeed; running all checks.'
      break
      ;;
    missing)
      missing=$((missing + 1))
      if ((missing >= 4)); then
        echo 'No matching main run found; running all checks.'
        break
      fi
      sleep 5
      ;;
    running)
      missing=0
      sleep 15
      ;;
  esac
done

echo 'reuse=false' >> "$GITHUB_OUTPUT"
