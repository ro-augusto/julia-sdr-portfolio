# Infrastructure

The local examples are not a VPS backup. They use fresh volumes, synthetic data and local secrets. The handoff demo and the deployment reference both bind Nginx to localhost port 8080; start one at a time.

| Service | Handoff demo | Deployment reference |
| --- | --- | --- |
| n8n | Runs a manual workflow with local events | n8n with SQLite internals and external task runners |
| PostgreSQL | Minimal demo schema with conversations, inbox, outbox and catalog | PostgreSQL 16 + pgvector and the sanitized application schema |
| Nginx | Loopback reverse proxy | Loopback proxy plus a separate host example |
| WAHA | Optional, off by default | Optional, internal only; no session supplied |

## Handoff demo

From the repository root, use Docker with Compose v2:

```sh
cd infra
umask 077
(
  set -C
  for key in POSTGRES_PASSWORD N8N_ENCRYPTION_KEY WAHA_API_KEY N8N_RUNNERS_AUTH_TOKEN; do
    printf '%s=%s\n' "$key" "$(openssl rand -hex 32)"
  done > .env
)
docker compose config --quiet
docker compose up -d
curl -fsS http://127.0.0.1:8080/healthz
```

If `.env` already exists, keep it and set the missing keys manually. See [the handoff walkthrough](handoff.md) to import the workflow and check the stored events. The local stack does not send anything to WhatsApp or connect to a CRM. Use `docker compose down` to stop it; named volumes are kept.

## Deployment reference

Stop the demo first. From `infra/`, with the same four variables set for local use:

```sh
docker compose -f compose.reference.yaml config --quiet
docker compose -f compose.reference.yaml up -d
docker compose -f compose.reference.yaml exec -T postgres psql -U demo -d julia_reference -c '\dt julia.*'
```

This initializes the database but does not import or activate workflows. The [schema](../infra/schema.reference.sql) retains production-shaped C2S/WAHA fields, but has no production records or grants. The [operational lab](operational-lab.md) shows how the workflow chain runs with simulated providers. To try the optional WAHA profile locally, pin a tested image and use a dedicated test account.

## Nginx on a host

The [host example](../infra/nginx.host.example.conf) uses two virtual hosts and terminates TLS. It preserves WebSocket upgrades and separates the n8n and WAHA upstreams. It's not the same as the [local proxy](../infra/nginx.demo.conf), which uses HTTP on loopback.

Before deploying, keep the upstreams on loopback, configure domains and certificates, and validate with `nginx -t`. The proxy isn't authentication: restrict administrative access, configure WAHA's API key, and set n8n's HTTPS URLs, secure cookies and actual trusted proxy hops. No certificates, private keys or access-control files are supplied.
