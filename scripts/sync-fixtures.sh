#!/usr/bin/env bash
# Copies the conformance fixtures from fishaudio/fish-agent-sdk into the tests.
#
# The fixtures are the test cases every Fish Agent SDK runs. They are written
# in that repository (packages/protocol/fixtures); the copy here is never
# edited by hand. SOURCE records the commit the copy was taken from.
#
# Usage: scripts/sync-fixtures.sh [ref]     (ref defaults to main)
set -euo pipefail

repo="fishaudio/fish-agent-sdk"
ref="${1:-main}"
dest="$(cd "$(dirname "$0")/.." && pwd)/Tests/FishAgentTests/Fixtures"

auth=()
if [ -n "${GITHUB_TOKEN:-}" ]; then auth=(-H "Authorization: Bearer $GITHUB_TOKEN"); fi

sha="$(curl -fsSL ${auth[@]+"${auth[@]}"} -H "Accept: application/vnd.github.sha" "https://api.github.com/repos/$repo/commits/$ref")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "https://codeload.github.com/$repo/tar.gz/$sha" | tar -xz -C "$tmp" --strip-components=1

if [ ! -d "$tmp/packages/protocol/fixtures" ]; then
  echo "No packages/protocol/fixtures in $repo at $ref ($sha)" >&2
  exit 1
fi

rm -rf "$dest"
cp -R "$tmp/packages/protocol/fixtures" "$dest"
echo "$repo $sha" > "$dest/SOURCE"
echo "Fixtures copied from $repo at $sha"
