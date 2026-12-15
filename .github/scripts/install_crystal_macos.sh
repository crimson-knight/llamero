#!/usr/bin/env bash
# Installs Crystal on a macOS runner from the release tarball, pinned by version
# and sha256 (the release asset's sha256 matches GitHub's published asset
# digest), and puts it on PATH for later steps. A checksum mismatch, a failed
# download or a missing tool stops the job.
#   .github/scripts/install_crystal_macos.sh
set -euo pipefail

CRYSTAL_VERSION=1.22.3
CRYSTAL_TARBALL="crystal-${CRYSTAL_VERSION}-1-darwin-universal.tar.gz"
CRYSTAL_TARBALL_SHA256=a37341e3caca06790bd89447e0c264d9f0d9824e0eae050e35bdebb027796433

: "${RUNNER_TEMP:?RUNNER_TEMP must be set}"
: "${GITHUB_PATH:?GITHUB_PATH must be set}"

curl -fsSL -o "$RUNNER_TEMP/$CRYSTAL_TARBALL" \
  "https://github.com/crystal-lang/crystal/releases/download/${CRYSTAL_VERSION}/$CRYSTAL_TARBALL"
echo "$CRYSTAL_TARBALL_SHA256  $RUNNER_TEMP/$CRYSTAL_TARBALL" | shasum -a 256 -c -
mkdir -p "$RUNNER_TEMP/crystal"
tar -xzf "$RUNNER_TEMP/$CRYSTAL_TARBALL" -C "$RUNNER_TEMP/crystal" --strip-components=1
# The runner puts later GITHUB_PATH lines first: embedded/bin (shards) goes in
# before bin, so `crystal` is bin's wrapper, which sets the standard library
# path, not the bare compiler in embedded/bin.
echo "$RUNNER_TEMP/crystal/embedded/bin" >> "$GITHUB_PATH"
echo "$RUNNER_TEMP/crystal/bin" >> "$GITHUB_PATH"
