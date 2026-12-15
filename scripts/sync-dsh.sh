#!/usr/bin/env bash
# Materialize official Node + @deepseek-ai/dsh@pin into vendor/dsh.
# Run on the target OS/arch. Output is gitignored.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PIN="${1:-}"
if [[ -z "$PIN" ]]; then
  PIN="$(tr -d '[:space:]' < "$ROOT/dsh.version")"
fi
if [[ -z "$PIN" ]]; then
  echo "dsh.version is empty" >&2
  exit 1
fi

# dsh 0.3.0 needs node ^24.22.3. 24.24.0 is the 2026-12-07 security release;
# the SHA-256 of each archive below is from that release's SHASUMS256.txt,
# whose signature (Antoine du Hamel, 5BE8A3F6C8A5C01D106C0AD820B1A390B168D356,
# one of the releasers in nodejs/node's README) was checked on 2026-12-14.
# Another NODE_VERSION needs NODE_SHA256 set to its archive's SHA-256.
NODE_VERSION="${NODE_VERSION:-24.24.0}"
node_pinned_sha256() {
  [[ "$NODE_VERSION" == "24.24.0" ]] || return 0
  case "$1" in
    node-v24.24.0-darwin-arm64.tar.gz) echo a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14 ;;
    node-v24.24.0-darwin-x64.tar.gz) echo 584e8ea7a28ae61bd74d550c23883026b6febf7c0def35588a0ff62128875272 ;;
    node-v24.24.0-linux-arm64.tar.gz) echo b6f6681e3560e4d61ffbcd6686e25640624276f4b6b28015647bbeee0fb9a5a8 ;;
    node-v24.24.0-linux-x64.tar.gz) echo dde10a3a9dc4b3a942ecd0aef322dd9ed3ad869eebe7988cfba8101efd6ea937 ;;
    node-v24.24.0-win-arm64.zip) echo e182bd1026a6811c5ef22d8380dcc0bbb78006f752ee911f830f9b418e0da22f ;;
    node-v24.24.0-win-x64.zip) echo 97cde0e6f2bfc44422cdb37ea507ca06f257b8bd70852ee532d44684e46561fc ;;
  esac
}
sha256_of() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}
DEST="${DSH_VENDOR_DIR:-$ROOT/vendor/dsh}"
TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

os="$(uname -s)"
arch="$(uname -m)"
case "$os" in
  Darwin) node_os=darwin ;;
  Linux) node_os=linux ;;
  MINGW*|MSYS*|CYGWIN*) node_os=win ;;
  *) echo "unsupported OS: $os" >&2; exit 1 ;;
esac
case "$arch" in
  arm64|aarch64) node_arch=arm64 ;;
  x86_64|amd64) node_arch=x64 ;;
  *) echo "unsupported arch: $arch" >&2; exit 1 ;;
esac

if [[ "$node_os" == "win" ]]; then
  node_archive="node-v${NODE_VERSION}-${node_os}-${node_arch}.zip"
  node_url="https://nodejs.org/dist/v${NODE_VERSION}/${node_archive}"
else
  node_archive="node-v${NODE_VERSION}-${node_os}-${node_arch}.tar.gz"
  node_url="https://nodejs.org/dist/v${NODE_VERSION}/${node_archive}"
fi

echo "syncing @deepseek-ai/dsh@${PIN} + node ${NODE_VERSION} (${node_os}-${node_arch})"
want="${NODE_SHA256:-$(node_pinned_sha256 "$node_archive")}"
if [[ -z "$want" ]]; then
  echo "no SHA-256 for $node_archive: set NODE_SHA256 (from the release's signed SHASUMS256.txt)" >&2
  exit 1
fi
# Download and check before touching DEST, so a failed download keeps the old runtime.
curl -fsSL "$node_url" -o "$TMP/$node_archive"
got="$(sha256_of "$TMP/$node_archive")"
if [[ "$got" != "$want" ]]; then
  echo "$node_archive: SHA-256 $got, expected $want" >&2
  exit 1
fi
rm -rf "$DEST"
mkdir -p "$DEST"

if [[ "$node_os" == "win" ]]; then
  extracted="$TMP/node-v${NODE_VERSION}-${node_os}-${node_arch}"
  if command -v unzip >/dev/null; then
    unzip -q "$TMP/$node_archive" -d "$TMP"
  else
    python -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$TMP/$node_archive" "$TMP"
  fi
  cp "$extracted/node.exe" "$DEST/node.exe"
else
  tar -xzf "$TMP/$node_archive" -C "$TMP"
  extracted="$TMP/node-v${NODE_VERSION}-${node_os}-${node_arch}"
  cp "$extracted/bin/node" "$DEST/node"
  chmod +x "$DEST/node"
fi

# Use the host npm to install the pinned CLI into DEST.
# The bundled node binary is what the desktop shell execs at runtime.
# From 0.3, dsh-client-ui-sidechat (side conversations, which Qiao turns on)
# comes along: an opt-in package outside dsh's dependency tree, published at
# the same version as dsh, needing only packages dsh already installs. 0.2.x
# has no release of it.
EXTRA=()
case "$PIN" in
  0.0.*|0.1.*|0.2.*) ;;
  *) EXTRA=("@deepseek-ai/dsh-client-ui-sidechat@${PIN}") ;;
esac
npm install --prefix "$DEST" --omit=dev --no-fund --no-audit "@deepseek-ai/dsh@${PIN}" ${EXTRA[@]+"${EXTRA[@]}"}

if [[ ! -f "$DEST/node_modules/@deepseek-ai/dsh/lib/bin.js" ]]; then
  echo "npm install did not produce @deepseek-ai/dsh/lib/bin.js" >&2
  exit 1
fi
if [[ ${#EXTRA[@]} -gt 0 && ! -f "$DEST/node_modules/@deepseek-ai/dsh-client-ui-sidechat/package.json" ]]; then
  echo "npm install did not produce @deepseek-ai/dsh-client-ui-sidechat" >&2
  exit 1
fi

printf '%s\n' "$PIN" > "$DEST/VERSION"
bash "$ROOT/scripts/prune-dsh.sh" "$DEST"
echo "runtime ready at $DEST"
