#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/herdwright-build.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
HERDR_REF="${HERDR_REF:-9a9ae13d998e6ed74c76e8eb13bdeb2e1420f50c}"
AGENT_REF="${AGENT_REF:-c9b8b6328877755685e1233b3770f78a68f2a5d1}"
WORK_DIR="$WORK" HERDR_REF="$HERDR_REF" AGENT_REF="$AGENT_REF" bash "$ROOT/check-patches.sh"
HERDR="$WORK/herdr"
AGENT="$WORK/gpui-agent"
# Integrate the published agent backend without replacing Herdr's vendored GPUI.
# All edits are exact-match checked; upstream drift is a hard failure.
python3 - "$HERDR/Cargo.toml" "$AGENT" <<'PY'
import pathlib, sys
cargo = pathlib.Path(sys.argv[1])
agent = pathlib.Path(sys.argv[2])
manifest = agent / 'gpui/Cargo.toml'
s = manifest.read_text()
if s.count('version = "=0.3.9"') != 3: raise SystemExit('Expected three gpui-agent GPUI version requirements')
manifest.write_text(s.replace('version = "=0.3.9"', 'version = "=0.3.8"'))
s = cargo.read_text()
needle = '[dependencies]\n'
if s.count(needle) != 1: raise SystemExit('Expected one [dependencies] section')
if 'gpui-agent' in s: raise SystemExit('gpui-agent integration already exists; refusing ambiguous edit')
s = s.replace(needle, needle + 'gpui-agent = { path = "' + (agent / 'gpui/gpui-agent').as_posix() + '", optional = true, default-features = false, features = ["gpui-pre-0-3-9"] }\n', 1)
s = s.replace('[dependencies]\n', '[features]\ndefault = []\nagent = ["dep:gpui-agent", "gpui/test-support"]\n\n[dependencies]\n', 1)
cargo.write_text(s)
main = cargo.parent / 'src/main.rs'
t = main.read_text()
needle = '        .run(move |cx| {\n'
if t.count(needle) != 1: raise SystemExit('Expected one application run callback')
t = t.replace(needle, needle + '            #[cfg(feature = "agent")]\n            gpui_agent::init(cx);\n', 1)
main.write_text(t)
PY
cp "$ROOT/tests/agent_integration.rs" "$HERDR/tests/agent_integration.rs"
cat >> "$HERDR/Cargo.toml" <<'EOF'

[[test]]
name = "agent_integration"
path = "tests/agent_integration.rs"
harness = false
required-features = ["agent"]
EOF
cd "$HERDR"
rustup toolchain install 1.98.1 --profile minimal
rustup component add rustfmt clippy --toolchain 1.98.1
export RUSTUP_TOOLCHAIN=1.98.1
cargo metadata --format-version 1 > /dev/null
python3 - <<'PY'
import hashlib, json, pathlib, subprocess
root = pathlib.Path('.')
metadata = json.loads(subprocess.check_output(['cargo', 'metadata', '--no-deps', '--format-version', '1', '--locked']))
workspace = {pkg['name'] for pkg in metadata['packages'] if pkg['id'] in metadata['workspace_members']}
packages = []
for block in root.joinpath('Cargo.lock').read_text().split('[[package]]')[1:]:
    fields = {}
    for line in block.splitlines():
        for key in ('name', 'version', 'source', 'checksum'):
            prefix = key + ' = "'
            if line.startswith(prefix) and line.endswith('"') and key not in fields:
                fields[key] = line[len(prefix):-1]
    name = fields['name']
    if fields.get('source', '') or name not in workspace:
        packages.append('\t'.join([name, fields['version'], fields.get('source', ''), fields.get('checksum', '')]))
packages.sort()
manifest = root.joinpath('Cargo.toml').read_text().replace('\r\n', '\n')
in_package = False
lines = []
for line in manifest.split('\n'):
    if line.startswith('['): in_package = line == '[package]'
    lines.append('version = "<workspace version>"' if in_package and line.startswith('version = ') else line)
notices = root / 'THIRD-PARTY-NOTICES'
text = notices.read_text()
for name, content in [('Cargo.lock', '\n'.join(packages)), ('Cargo.toml', '\n'.join(lines))]:
    prefix = 'Input-SHA256: '
    matches = [line for line in text.splitlines() if line.startswith(prefix) and line.endswith(' ' + name)]
    if len(matches) != 1: raise SystemExit(f'Expected one notice fingerprint for {name}')
    text = text.replace(matches[0], f'{prefix}{hashlib.sha256(content.encode()).hexdigest()} {name}')
notices.write_text(text)
PY
printf '\n----------------------------------------------------------------------\ngpui-agent and gpui-agent-protocol\nhttps://github.com/wsp-labs/gpui-agent\n\n' >> THIRD-PARTY-NOTICES
cat "$AGENT/LICENSE" >> THIRD-PARTY-NOTICES
cargo test --locked --config 'profile.dev.package."*".opt-level=0' --features agent --no-run
if [ "$(uname -s)" = Darwin ]; then
  only=()
  for t in tests/*.rs; do
    name=$(basename "$t" .rs)
    [ "$name" = shot_pixels ] || only+=(--test "$name")
  done
  only+=(--bins)
  cargo test --locked --config 'profile.dev.package."*".opt-level=0' --features agent "${only[@]}"
  HERDR_SHOT_NATIVE_TEST=1 cargo test --locked --config 'profile.dev.package."*".opt-level=0' --features agent --test shot_pixels
else
  cargo test --locked --config 'profile.dev.package."*".opt-level=0' --features agent -- --test-threads 4
fi
cargo build --release --features agent
mkdir -p "$ROOT/artifacts"
cp target/release/herdr-app "$ROOT/artifacts/herdr-app"
bash "$ROOT/smoke.sh"
