#!/usr/bin/env bash
# Runs only against a fresh, isolated Compose project created by this script.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

umask 077
scratch="$(mktemp -d)"
project="julia-smoke-$(openssl rand -hex 8)"
for key in POSTGRES_PASSWORD N8N_ENCRYPTION_KEY WAHA_API_KEY; do
  printf '%s=%s\n' "$key" "$(openssl rand -hex 32)"
done > "$scratch/demo.env"
compose=(docker compose --env-file "$scratch/demo.env" -p "$project" -f compose.yaml)
cleanup() {
  local status=$?
  trap - EXIT
  if (( status != 0 )); then "${compose[@]}" logs --tail=50 >&2 || true; fi
  "${compose[@]}" down --volumes --remove-orphans >/dev/null 2>&1 || true
  rm -rf -- "$scratch"
  exit "$status"
}
trap cleanup EXIT

"${compose[@]}" config --quiet
"${compose[@]}" up -d
for _ in {1..90}; do
  if curl -fsS http://127.0.0.1:8080/healthz/readiness > /dev/null 2>&1; then break; fi
  sleep 2
done
curl -fsS http://127.0.0.1:8080/healthz/readiness > /dev/null

"${compose[@]}" run --rm --no-deps -T --entrypoint sh \
  -v "$PWD/../n8n/n8n-handoff-demo.json:/tmp/n8n-handoff-demo.json:ro" n8n -eu <<'INNER'
umask 077
credentials="$(mktemp)"
trap 'rm -f "$credentials"' EXIT
node -e '
  const p = process.env;
  const data = {host:p.DB_POSTGRESDB_HOST,port:5432,database:p.DB_POSTGRESDB_DATABASE,
                user:p.DB_POSTGRESDB_USER,password:p.DB_POSTGRESDB_PASSWORD,ssl:"disable"};
  require("node:fs").writeFileSync(process.argv[1],JSON.stringify([{
    id:"JuliaDemoPostgres",name:"Julia Demo Postgres",type:"postgres",data
  }]));
' "$credentials"
n8n import:credentials --input="$credentials"
rm -f "$credentials"
n8n import:workflow --input=/tmp/n8n-handoff-demo.json
n8n execute --id=JuliaDemoHandoff
INNER

observed="$("${compose[@]}" exec -T postgres psql -At -v ON_ERROR_STOP=1 -U demo -d julia_demo <<'SQL'
SELECT c.owner,
       (SELECT count(*) FROM julia_demo.inbox i WHERE i.conversation_id=c.id),
       (SELECT count(*) FROM julia_demo.outbox o WHERE o.conversation_id=c.id),
       (SELECT i.decision FROM julia_demo.inbox i WHERE i.event_id=c.id||':after')
FROM julia_demo.conversations c WHERE c.id LIKE 'handoff-%';
SQL
)"
[[ "$observed" == 'human|6|1|blocked_human' ]]
printf 'Verified n8n and persisted PostgreSQL outcome: %s\n' "$observed"
