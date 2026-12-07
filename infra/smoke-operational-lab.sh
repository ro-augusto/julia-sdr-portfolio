#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
project="julia-lab-$(openssl rand -hex 8)"
compose=(docker compose -p "$project" -f compose.operational-lab.yaml)
cleanup() {
  local code=$?
  trap - EXIT
  if (( code != 0 )); then
    "${compose[@]}" logs --tail=70 >&2 || true
    "${compose[@]}" exec -T fixture node /lab/operational-lab.mjs state >&2 || true
  fi
  "${compose[@]}" down --volumes --remove-orphans >/dev/null 2>&1 || true
  exit "$code"
}
trap cleanup EXIT

"${compose[@]}" config --quiet
"${compose[@]}" up -d --wait postgres fixture
"${compose[@]}" run --rm -T --no-deps --entrypoint sh n8n -eu <<'SH'
p="$(mktemp -d)"
trap 'rm -rf "$p"' EXIT
flows="$(node /lab/operational-lab.mjs prepare "$p")"
n8n import:credentials --input="$p/credentials.json"
rm -f "$p/credentials.json"
n8n import:workflow --input="$p/workflows.json"
for id in $flows; do
  n8n publish:workflow --id="$id"
done
SH
"${compose[@]}" up -d n8n
for _ in {1..90}; do
  if "${compose[@]}" exec -T fixture node -e 'fetch("http://n8n:5678/healthz/readiness").then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))'; then break; fi
  sleep 2
done
"${compose[@]}" exec -T fixture node -e 'fetch("http://n8n:5678/healthz/readiness").then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))'
"${compose[@]}" exec -T fixture node /lab/operational-lab.mjs probe
event() { "${compose[@]}" exec -T fixture node /lab/operational-lab.mjs event "$1"; }
state() { "${compose[@]}" exec -T fixture node /lab/operational-lab.mjs state; }
db() {
  "${compose[@]}" exec -T postgres psql -At -v ON_ERROR_STOP=1 -U julia_lab -d julia_lab -c "$1"
}

echo 'CRM intake -> shared engine -> fixture delivery'
event crm
state | node -e 'const a=require("node:assert/strict"),s=JSON.parse(require("node:fs").readFileSync(0));a.deepEqual(s.unexpected,[]);a.equal(s.sends.length,1);a.ok(s.model.some(x=>x.model==="fixture-agent"));'
[[ "$(db "select status||'|'||coalesce((initial_sent_at is not null)::text,'false') from public.sdr_conversations where c2s_lead_id='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'")" == 'AI_ACTIVE|true' ]]

echo 'Eligible stale conversation -> reactivation -> duplicate tick blocked'
db "update public.sdr_conversations set initial_sent_at=now()-interval '6 hours', last_outbound_at=now()-interval '6 hours' where c2s_lead_id='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'" >/dev/null
event reactivation
[[ "$(db "select count(*) from public.sdr_outbox where kind='reactivation' and status='sent'")" == '1' ]]
reactivated="$(state)"
event reactivation
[[ "$(state)" == "$reactivated" ]]

echo 'WAHA voice note -> download -> multipart transcription -> shared engine'
event audio
state | node -e 'const a=require("node:assert/strict"),s=JSON.parse(require("node:fs").readFileSync(0));a.deepEqual(s.unexpected,[]);a.deepEqual(s.transcriptions,["validated-wav"]);a.ok(s.model.some(x=>x.audio));'
[[ "$(db "select count(*) from public.sdr_messages where direction='inbound' and body like '%Gostaria de informações sobre a visita.%'")" == '1' ]]

echo 'Invalid audio -> controlled fallback; no additional transcription'
event audio-invalid
state | node -e 'const a=require("node:assert/strict"),s=JSON.parse(require("node:fs").readFileSync(0));a.deepEqual(s.unexpected,[]);a.deepEqual(s.transcriptions,["validated-wav"]);a.match(s.sends.at(-1).text,/não consegui entender o conteúdo/);'

echo 'Catalog question -> authorized retrieval -> pgvector -> reply'
event catalog
state | node -e 'const a=require("node:assert/strict"),s=JSON.parse(require("node:fs").readFileSync(0));a.deepEqual(s.unexpected,[]);a.deepEqual(s.embeddings,["Qual é a metragem do Edifício Horizonte?"]);a.ok(s.model.some(x=>x.catalog==="found"));a.match(s.sends.at(-1).text,/73 m²/);'
[[ "$(db "select count(*) from julia.tool_logs where capability_id='search_properties' and authorized and result_code='ok'")" == '1' ]]

echo 'WhatsApp inbound -> human handoff'
event handoff
state | node -e 'const a=require("node:assert/strict"),s=JSON.parse(require("node:fs").readFileSync(0));a.deepEqual(s.unexpected,[]);a.ok(s.model.some(x=>x.handoff));a.ok(s.tags.includes("Atendimento Humano"));a.ok(!s.tags.includes("Atendimento IA"));'
[[ "$(db "select status from public.sdr_conversations where c2s_lead_id='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'")" == 'HUMAN_ACTIVE' ]]
before="$(state)"

echo 'Inbound after handoff cannot reach the model; replay cannot send twice'
event after
after="$(state)"
event after
replay="$(state)"
node --input-type=module - "$before" "$after" "$replay" <<'JS'
import assert from 'node:assert/strict';
const [before, after, replay] = process.argv.slice(2).map(JSON.parse);
assert.deepEqual(after.unexpected, []);
assert.deepEqual(after.model, before.model);
assert.deepEqual(replay, after);
JS
[[ "$(db "select count(*) from public.sdr_events where kind='inbound' and event_key='wa:Julia:lab-inbound-2'")" == '1' ]]
[[ "$(db "select status from public.sdr_conversations where c2s_lead_id='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'")" == 'HUMAN_ACTIVE' ]]
echo 'Verified CRM intake, reactivation, voice notes, catalog retrieval, handoff and replay in the isolated lab.'
