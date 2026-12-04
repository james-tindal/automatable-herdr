#!/usr/bin/env bash
set -euo pipefail

tag='herdr-app-0.1.18-gpui-agent-0.1.0'
printf 'Build provenance attestations:\n\n' > release-notes.md
cat attestations/*.md >> release-notes.md
gh release list --json tagName,isDraft,isPrerelease --limit 1000 | python3 scripts/latest-release.py "$tag" > latest.txt
if gh api "repos/$GH_REPO/git/ref/tags/$tag" > /dev/null; then
  gh api --method PATCH "repos/$GH_REPO/git/refs/tags/$tag" -f sha="$TARGET_COMMIT" -F force=true
else
  gh api --method POST "repos/$GH_REPO/git/refs" -f ref="refs/tags/$tag" -f sha="$TARGET_COMMIT"
fi
gh release create "$tag" dist/* --target "$TARGET_COMMIT" --title "$tag" --notes-file release-notes.md --latest="$(<latest.txt)"
