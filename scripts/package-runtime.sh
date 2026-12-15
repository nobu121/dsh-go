#!/usr/bin/env bash
# Zip vendor/dsh as dsh-runtime-<os>-<arch>.zip (top-level node + npm tree)
# and write the runtime.json the shell reads to learn the current dsh version.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN_DIR="${BIN_DIR:-$ROOT/bin}"
DEST="${DSH_VENDOR_DIR:-$ROOT/vendor/dsh}"
os="$(uname -s)"
arch="$(uname -m)"
case "$os" in
  Darwin) goos=darwin ;;
  Linux) goos=wsl ;;
  MINGW*|MSYS*|CYGWIN*|Windows_NT) goos=windows ;;
  *) echo "unsupported OS: $os" >&2; exit 1 ;;
esac
case "$arch" in
  arm64|aarch64) goarch=arm64 ;;
  x86_64|amd64) goarch=amd64 ;;
  *) echo "unsupported arch: $arch" >&2; exit 1 ;;
esac

if [[ ! -x "$DEST/node" && ! -f "$DEST/node.exe" ]]; then
  echo "missing $DEST; run scripts/sync-dsh.sh first" >&2
  exit 1
fi
if [[ ! -f "$DEST/node_modules/@deepseek-ai/dsh/lib/bin.js" ]]; then
  echo "missing @deepseek-ai/dsh in $DEST" >&2
  exit 1
fi

# Files dsh reads at run time that a prune step must not drop: the 0.2.2-rc.3
# zips went out without any *.md, so skill-office lost its Office skills and
# the agent preset its dsh-doc skill, and nothing failed. Checked per package
# present in this runtime (the Windows sandbox package exists only on Windows),
# plus every package whose package.json `files` lists its assets directory
# must still have a file under assets/. Qiao's publish-runtime.sh checks the
# zips the same way before publishing them.
python3 - "$DEST/node_modules" <<'PY'
import json, os, re, sys
nm = sys.argv[1]
required = {
    "@deepseek-ai/dsh-skill-office": ["assets/office/SKILL.md"],
    "@deepseek-ai/dsh-agent-preset": ["skills/dsh-doc/SKILL.md"],
    "@deepseek-ai/dsh-sandbox-windows-acl": ["assets/diagnose-windows-sandbox-acl/SKILL.md"],
}
# Before 0.3 skill-office also shipped one skill per format; 0.3 has the one office skill.
OFFICE_FORMATS = ["assets/office-docx/SKILL.md", "assets/office-pptx/SKILL.md", "assets/office-xlsx/SKILL.md"]
problems = []
for pkg, files in required.items():
    base = os.path.join(nm, *pkg.split("/"))
    if not os.path.isfile(os.path.join(base, "package.json")):
        continue
    if pkg == "@deepseek-ai/dsh-skill-office":
        with open(os.path.join(base, "package.json"), encoding="utf-8") as f:
            version = str(json.load(f).get("version", ""))
        if re.match(r"^0\.[0-2]\.", version):
            files = files + OFFICE_FORMATS
    problems += [f"missing {pkg}/{rel}" for rel in files if not os.path.isfile(os.path.join(base, *rel.split("/")))]
assets_entry = re.compile(r"^(?:\./)?assets(?:/\**)?/?$")
for dp, dns, fns in os.walk(nm):
    if "package.json" not in fns:
        continue
    try:
        with open(os.path.join(dp, "package.json"), encoding="utf-8") as f:
            listed = json.load(f).get("files")
    except (OSError, ValueError, AttributeError):
        continue
    if not isinstance(listed, list) or not any(isinstance(x, str) and assets_entry.match(x) for x in listed):
        continue
    assets = os.path.join(dp, "assets")
    if not any(fns2 for _, _, fns2 in os.walk(assets)):
        problems.append(f"{os.path.relpath(dp, nm)}: package.json ships assets/, the runtime has none")
for problem in problems:
    print(problem, file=sys.stderr)
if problems:
    print("runtime files are missing (see above): check scripts/prune-dsh.sh", file=sys.stderr)
    sys.exit(1)
PY

mkdir -p "$BIN_DIR"
asset="dsh-runtime-${goos}-${goarch}.zip"
out="$BIN_DIR/$asset"
rm -f "$out"
(
  cd "$DEST"
  if command -v zip >/dev/null; then
    zip -9 -qr -y "$out" . -x '*.DS_Store' -x '*.DS_Store/*'
  else
    python3 -c "import shutil,sys; shutil.make_archive(sys.argv[1], 'zip', sys.argv[2])" \
      "${out%.zip}" "$DEST"
  fi
)

ver="$(tr -d '[:space:]' < "$DEST/VERSION" 2>/dev/null || true)"
if [[ -z "$ver" ]]; then
  echo "missing $DEST/VERSION; run scripts/sync-dsh.sh first" >&2
  exit 1
fi
cat > "$BIN_DIR/runtime.json" <<EOF
{
  "version": "${ver}",
  "updated": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF

echo "$out"
echo "$BIN_DIR/runtime.json"
