# Deployment reference

This example is derived from the post-cleanup database structure and the service roles in the source Compose file. It intentionally runs on loopback and does not restore production, contact providers or reuse credentials.

| Role | Source configuration | Local reference |
| --- | --- | --- |
| n8n | n8n and external task runners; the supplied service does not declare a PostgreSQL backend for n8n itself | SQLite for n8n internals, external runner of the same version |
| PostgreSQL | PostgreSQL 16 and pgvector for application state, queues and catalog | Separate pgvector service, with a fresh volume and the sanitized 22-table structure |
| WAHA | Separate WhatsApp API service | Optional internal Compose profile; the offline fixtures need no WhatsApp session |
| Nginx | Two host virtual hosts terminate TLS for n8n and WAHA | Local Compose proxy plus a separate [sanitized host reference](NGINX.md) |
| Sandbox and search | Separate sandbox services and SearXNG | Omitted; not required to run the offline examples |

No production hostnames, credentials, account IDs, session state, or lead records are required. The reference DDL includes the production-shaped C2S and WAHA fields so their integration boundaries are visible. It is not the provider-neutral contract. Ownership and grants are omitted; functions use invoker privileges, not the production privilege model.

## Run

Follow [the local setup](DEPLOYMENT.md) to create the three demo secrets in `.env`. Add a fourth, `N8N_RUNNERS_AUTH_TOKEN`, with a fresh value from `openssl rand -hex 32`. Then:

```sh
docker compose -f compose.reference.yaml config --quiet
docker compose -f compose.reference.yaml up -d
docker compose -f compose.reference.yaml ps
docker compose -f compose.reference.yaml exec -T postgres psql -U demo -d julia_reference -c '\dt julia.*'
```

Use this file **instead of** the other Compose file; both publish localhost port 8080. Nginx serves the n8n editor at `http://127.0.0.1:8080/`. This starts the stack and initializes the database. It does not import or connect an n8n workflow to the application database. WAHA is off by default; the fixtures exercise its documented payloads without sending anything.
