#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HERDR_REF="${HERDR_REF:-9a9ae13d998e6ed74c76e8eb13bdeb2e1420f50c}"
AGENT_REF="${AGENT_REF:-c9b8b6328877755685e1233b3770f78a68f2a5d1}"
if [[ -n "${WORK_DIR:-}" ]]; then
  WORK="$WORK_DIR"
else
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/herdwright-patches.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
fi
mkdir -p "$WORK"
fetch() {
  local repo="$1" dest="$2" ref="$3"
  git clone --no-checkout "$repo" "$dest"
  git -C "$dest" fetch --depth=1 origin "$ref"
  git -C "$dest" checkout --detach FETCH_HEAD
  git -C "$dest" submodule update --init --recursive
}
fetch https://github.com/herdrdev/herdr-app.git "$WORK/herdr" "$HERDR_REF"
fetch https://github.com/wsp-labs/gpui-agent.git "$WORK/gpui-agent" "$AGENT_REF"
herdr_commit="$(git -C "$WORK/herdr" rev-parse HEAD)"
if [[ "$herdr_commit" == 9a9ae13d998e6ed74c76e8eb13bdeb2e1420f50c ]]; then
  agent_commit="$(git -C "$WORK/gpui-agent" rev-parse HEAD)"
  [[ "$agent_commit" == c9b8b6328877755685e1233b3770f78a68f2a5d1 ]] || {
    echo 'The v0.1.18 adjustment requires the pinned gpui-agent revision' >&2
    exit 1
  }
  patch -f -F 0 -p1 -d "$WORK/gpui-agent" < "$ROOT/patches/v0.1.18/agent.patch"
  # Herdr already implements and enables Linux/WGPU render-to-image.
  patches=("$WORK/gpui-agent/patches/gpui-pre-0.3.9/gpui-pre-0.3.9.patch")
else
  patches=("$WORK/gpui-agent"/patches/gpui-pre-0.3.9/*.patch)
fi
[[ -f "${patches[0]}" ]] || { echo 'No upstream agent patches found' >&2; exit 1; }
for file in "${patches[@]}"; do
  name="$(basename "$file" .patch)"
  case "$name" in
    gpui-pre-0.3.9) target="$WORK/herdr/vendor/gpui-pre" ;;
    gpui-pre-linux-0.3.9) target="$WORK/herdr/vendor/gpui-pre-linux" ;;
    gpui-pre-wgpu-0.3.9) target="$WORK/herdr/vendor/gpui-pre-wgpu" ;;
    *) echo "Unsupported patch: $name" >&2; exit 1 ;;
  esac
  [[ -d "$target" ]] || { echo "Missing expected vendored tree: $target" >&2; exit 1; }
  echo "Applying $name to $target"
  patch -f -F 0 -p1 -d "$target" < "$file"
done
if [[ "$herdr_commit" == 9a9ae13d998e6ed74c76e8eb13bdeb2e1420f50c ]]; then
  patch -f -F 0 -p1 -d "$WORK/herdr/vendor/gpui-pre" < "$ROOT/patches/v0.1.18/gpui.patch"
fi
echo 'All agent patches applied successfully.'
