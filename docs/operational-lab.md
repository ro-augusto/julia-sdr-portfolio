# Operational lab

Run the imported n8n workflows with the production-shaped PostgreSQL schema and synthetic CRM, WAHA, and model responses:

```sh
bash infra/smoke-operational-lab.sh
```

Use a local Docker Compose v2 installation with Node.js 22+ and OpenSSL. The script starts a disposable Compose project with no published ports and an internal network, seeds a fictional seller and module, and replaces provider addresses and credentials only in an ephemeral copy of the reference workflows. It starts the CRM and WhatsApp webhooks in that copy. A lab-only webhook runs one reactivation tick at a fixed business hour; real schedules and manual triggers stay off. Production is never contacted.

The check covers a fresh lead, a modeled first reply sent only to the WAHA fixture, a request for a human, and a message plus replay after transfer. The live-derived workflows can send a canned human-service acknowledgment; the invariant is that they must not re-enter AI qualification or issue another send on replay. The fixture also records CRM history writes and tag changes so the test can distinguish a real workflow result from a webhook that merely returned HTTP 200.

The extended check exercises a stale lead and a repeated reactivation tick, valid and invalid WhatsApp audio (mock transcription), and an authorized property lookup backed by pgvector (mock embeddings). The indexing form is not part of the test: the database starts with one fictional listing already indexed.

A passing lab is not validation with real credentials or providers, real transcription quality, or the wall-clock schedule. The temporary project and volumes are removed when the check ends.
