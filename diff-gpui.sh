#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: bash $0 <herdr-version>" >&2
  exit 2
fi

version="$1"
work="$(mktemp -d "${TMPDIR:-/tmp}/herdr-gpui-diff.XXXXXX")"
trap 'rm -rf "$work"' EXIT

git clone --no-checkout https://github.com/herdrdev/herdr-app.git "$work/herdr"
git -C "$work/herdr" checkout --detach "$version"
herdr="$work/herdr/vendor/gpui-pre"
gpui_version="$(python3 - "$herdr/Cargo.toml" <<'PY'
import sys
import tomllib

with open(sys.argv[1], 'rb') as manifest:
    package = tomllib.load(manifest)['package']
if package['name'] != 'gpui-pre':
    raise SystemExit('Expected the vendored gpui-pre package')
print(package['version'])
PY
)"

curl --fail --location --silent --show-error \
  "https://crates.io/api/v1/crates/gpui-pre/$gpui_version/download" \
  --output "$work/gpui-pre.crate"
mkdir "$work/upstream"
tar -xzf "$work/gpui-pre.crate" -C "$work/upstream" --strip-components=1

echo "Comparing Herdr $version with gpui-pre $gpui_version" >&2
set +e
diff -ruN "$work/upstream" "$herdr"
status=$?
set -e
if [[ $status -gt 1 ]]; then
  exit "$status"
fi
