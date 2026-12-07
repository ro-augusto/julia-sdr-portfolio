# Run the handoff demo

This is the end-to-end portfolio example: a manual n8n execution writes synthetic events to PostgreSQL and verifies that a message after human handoff does not create a reply. There are no CRM tags, external webhooks, language-model calls, or live WhatsApp messages.

1. Follow the [local Compose setup](infrastructure.md#handoff-demo) using `compose.yaml`, not `compose.reference.yaml`.
2. Open n8n at `http://127.0.0.1:8080/` and create a local owner. From the editor, import [n8n-handoff-demo.json](../n8n/n8n-handoff-demo.json).
3. In **Persist and verify handoff**, create or select a PostgreSQL credential: host `postgres`, port `5432`, database `julia_demo`, user `demo`, and your local `POSTGRES_PASSWORD`. SSL can be disabled for this isolated Compose network.
4. Click **Execute workflow**. The last node returns a unique `conversation_id`, `owner: human`, six stored events, one queued reply, and the decisions below. The SQL raises an error if those assertions do not hold.

| Fixture event | Expected decision |
| --- | --- |
| Register a CRM lead | `registered` |
| Message before AI opt-in | `blocked_unassigned` |
| Opt in from a local control | `ai_enabled` |
| First WhatsApp fixture message | `queued_for_ai` |
| Replay that message | `duplicate` |
| Transfer to a human | `human_handoff` |
| Next WhatsApp fixture message | `blocked_human` |

The one queued reply comes from before the handoff. There is no worker to send it. A production sender must also recheck conversation ownership before dispatching work already queued. The demo tests the gate that creates new work, not production delivery or reactivation.

From the `infra/` directory, inspect saved state after running the workflow:

```sh
docker compose exec -T postgres psql -U demo -d julia_demo -c \
  "SELECT id, owner FROM julia_demo.conversations WHERE id LIKE 'handoff-%';"
docker compose exec -T postgres psql -U demo -d julia_demo -c \
  "SELECT conversation_id, event_type, decision FROM julia_demo.inbox WHERE conversation_id LIKE 'handoff-%';"
```

If you previously started the demo with the older Compose file, the database volume already exists. Apply the additive demo migration to that **local** database instead of removing the volume:

```sh
docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U demo -d julia_demo < schema.handoff.sql
```

`schema.reference.sql` is the separate, sanitized production-shaped reference. Do not apply the demo migration to the production database.

## Automated smoke test

With Docker running and local port 8080 free, run `bash infra/smoke-handoff.sh` from the repository root. It starts a fresh Compose project, imports and executes the workflow with a temporary local credential, verifies the result directly in PostgreSQL, then removes only the containers and volumes it created.
