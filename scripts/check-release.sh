#!/usr/bin/env bash
set -euo pipefail

gh release list --json tagName --limit 1000 --jq '.[].tagName' > releases.txt
if grep -Fxq 'herdr-app-0.1.18-gpui-agent-0.1.0' releases.txt; then
  echo 'Release already exists' >&2
  exit 1
fi
echo "commit=$TARGET_COMMIT" >> "$GITHUB_OUTPUT"
