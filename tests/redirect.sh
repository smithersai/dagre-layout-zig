#!/usr/bin/env bash
# Each child inherits the seek position of the previous writer in the group.
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
place() {
  printf '{"width":240,"height":84,"ranksep":120,"nodesep":36,"marginx":%d,"marginy":24,"nodes":["a"],"edges":[]}\n' "$1" |
    zig-out/bin/dagre-layout
}
{
  place 24
  place 48
} > "$temp/points"
place 72 >> "$temp/points"
diff -u - "$temp/points" <<'EXPECTED'
{"positions":[{"x":24,"y":24}]}
{"positions":[{"x":48,"y":24}]}
{"positions":[{"x":72,"y":24}]}
EXPECTED
echo 'Grouped stdout and append verified'
