# Júlia deployment demo

This is a local, sanitized example, not a copy of the VPS. It shows the roles of the same four components: n8n orchestrates the workflow, WAHA is one WhatsApp provider, PostgreSQL holds the conversation state, and Nginx fronts n8n. Docker Compose starts the local services. The default stack does not connect to a CRM, WhatsApp, or a language model.

## Start locally

Requires Docker with Compose v2. From the repository root, create a new local `.env` (keep any existing file and set the three variables instead):

```sh
umask 077
(
  set -C
  for key in POSTGRES_PASSWORD N8N_ENCRYPTION_KEY WAHA_API_KEY; do
    printf '%s=%s\n' "$key" "$(openssl rand -hex 32)"
  done > .env
)
docker compose config --quiet
docker compose up -d
docker compose ps
curl -fsS http://127.0.0.1:8080/healthz
```

Open [n8n on localhost](http://127.0.0.1:8080/) and create a local owner. Once the n8n demo workflow is in your checkout, import it from the editor and run it manually. It keeps its own temporary state and does not write to the database. The Compose stack shows the services and their boundaries, not a fully wired production workflow.

Nginx is the only host port, bound to loopback. The example uses HTTP and disables secure cookies **only** for local use. Do not expose this configuration unchanged. n8n uses its own tables in `public`; the separate `julia_demo` schema illustrates what the application would persist.

## Database

`schema.demo.sql` creates a minimal conversation, inbox, outbox and catalog schema on first startup with a fresh volume. The real database has more tables; the demo does not mirror its schema or contain production rows. The three-dimensional vector column is just a placeholder for a catalog embedding.

```sh
docker compose exec -T postgres psql -U demo -d julia_demo -c '\dt julia_demo.*'
docker compose down
```

The named volumes remain after `down`. Removing the volumes deletes the local demo data. Do not point this file at production.

## WhatsApp and WAHA

`node --test test/*.test.mjs waha-demo.test.mjs` runs offline fixtures, including WAHA text intake and a delayed device acknowledgment. The generic adapter accepts already authenticated input; this example is not an HTTP webhook receiver. In an actual integration, authenticate webhooks before mapping, scope deduplication by account, and persist and reconcile outbound IDs.

An accepted send is not delivery. Track the provider message ID and session as awaiting acknowledgment; an ACK from the server alone leaves it pending. A device/read acknowledgment confirms delivery. A delayed or duplicate callback is not a reason to resend. The example models the state transition, not the sender or retry worker.

If you also want to start the WAHA container, set `WAHA_IMAGE` to a version you have tested and run `docker compose --profile waha up -d`. The service is internal-only and no session is linked by this repo. Do not pair a production account with the example. See [WAHA events](https://waha.devlike.pro/docs/how-to/events/#messageack) and [n8n proxy configuration](https://docs.n8n.io/hosting/configuration/configuration-examples/webhook-url/).
