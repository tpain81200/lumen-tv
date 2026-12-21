#!/usr/bin/env bash
# Builds the Lumen TV website and gathers everything the server's Docker image
# needs into one folder (default: deploy/context).
#   deploy/assemble.sh [destination]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="${1:-$root/deploy/context}"

(cd "$root/lumen_tv" && flutter build web --wasm --release --no-web-resources-cdn -o build/web-wasm)

mkdir -p "$dest"
rsync -a --delete --exclude .dart_tool --exclude build "$root/lumen_core/" "$dest/lumen_core/"
rsync -a --delete --exclude .dart_tool --exclude build "$root/server/" "$dest/server/"
rsync -a --delete "$root/lumen_tv/build/web-wasm/" "$dest/web/"
cp "$root/deploy/Dockerfile" "$root/deploy/.dockerignore" "$dest/"
echo "Build context ready in $dest"
