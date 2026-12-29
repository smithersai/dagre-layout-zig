#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
npm ci --ignore-scripts --no-audit --no-fund
fixture=force.json
hash=f05b7a45484ded0420ab389eedbe1ce210414a94a02ea5f72c82d824fa8dae6b
rev=f2c2ab63d14c72a805d36f7d05939cec6c50b9c4
curl --fail --silent --show-error --location --max-time 60 \
  "https://raw.githubusercontent.com/smithersai/flows-proto/$rev/apps/shared/fixtures/force/graph.json" \
  -o "$fixture.tmp"
echo "$hash  $fixture.tmp" | sha256sum -c -
mv "$fixture.tmp" "$fixture"
