# Júlia operational workflow reference

This folder's [bundle](../n8n/n8n-operational-reference.json) contains all 13 workflows from the published SDR chain and the separately saved manual catalog indexer. It preserves the operational logic and internal calls, but is not a production backup or an out-of-the-box live CRM integration. The [standalone handoff demo](handoff.md) remains the reproducible path without providers.

| Group | Workflows |
| --- | --- |
| Intake | CRM, WhatsApp, audio transcription |
| Conversations | Shared decision engine, orchestration, human handoff, notification to intake owner |
| Lifecycle | Follow-up preferences, reactivation, uncertain delivery reconciliation, turn/memory recovery, safe work recovery |
| Data | CRM conversation history, manual catalog indexing |

## Inspect or import

Use a **fresh local n8n instance**, not an existing or production workspace. Use the CLI so the internal workflow IDs are retained:

```sh
n8n import:workflow --input=./n8n/n8n-operational-reference.json
```

All workflows import inactive. A safe import check creates an isolated container without network access, imports the bundle, exports it again, and checks that all 14 are inactive and all 11 calls still resolve:

```sh
bash n8n/check-operational-import.sh
```

## What would be needed to operate it

- Set up the PostgreSQL/pgvector database using [the separate deployment reference](infrastructure.md) and configure its allowed sellers, settings, module versions, and a synthetic catalog. The schema intentionally has no production rows.
- Bind credentials using [the node-by-node inventory](../n8n/n8n-credential-bindings.json). For WAHA HTTP nodes, use Header Auth with the name `X-Api-Key`. Replace the reserved `.invalid` endpoints with test endpoints. Configure a test WAHA session and any provider-specific identity or tag mappings. The reference still speaks C2S and WAHA payloads; substituting endpoint URLs is not enough to support a different provider.
- Test webhook authentication, intake consent, human handoff, scheduled paths and outbound delivery in a separate environment before activating anything. The import check does not execute nodes, send messages, or exercise real providers.

The reference removes pinned records, credential IDs and names, installation and history metadata, production domains, and original workflow IDs. Relative SQL queries and provider fields are retained to show what the deployed workflows do.

For the provider-free execution test, see the [operational lab](operational-lab.md).
