#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
node verify-operational-workflows.mjs
docker run --rm --network none \
  --mount "type=bind,source=$PWD/n8n-operational-reference.json,target=/bundle/workflows.json,readonly" \
  --mount "type=bind,source=$PWD/verify-operational-workflows.mjs,target=/bundle/verify.mjs,readonly" \
  -e N8N_DIAGNOSTICS_ENABLED=false -e N8N_VERSION_NOTIFICATIONS_ENABLED=false \
  --entrypoint sh docker.n8n.io/n8nio/n8n:2.43.5 -eu -c '
    n8n import:workflow --input=/bundle/workflows.json
    n8n export:workflow --all --output=/tmp/imported.json
    node /bundle/verify.mjs /tmp/imported.json
  '
