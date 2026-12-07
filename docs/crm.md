# Adapt a CRM

The CRM adapter turns a vendor webhook into a `lead.created` or `lead.updated` event. It does not register webhooks, choose a lead owner, remove tags, make HTTP calls or send WhatsApp messages.

```js
import { normalizeCrmEvent } from '../adapters/crm/index.mjs';
import { created, mapping } from '../adapters/crm/example.mjs';

const event = normalizeCrmEvent(created, mapping);
```

Copy the example mapping and point it at your CRM's fields. Field paths are arrays of literal keys, such as `['record', 'id']`. If the provider uses an array, use a string index such as `['data', '0', 'id']` only for a guaranteed one-record shape. For a batch, unwrap records explicitly and call `normalizeCrmBatch(records, mapping)`, using the ID and time for each record. It maps all records in order or fails the batch with the zero-based index; no record is silently dropped. If you want partial acceptance, map each record explicitly and surface each rejected record as a structured error, without logging the payload. Convert numeric IDs or object-shaped tags to stable strings in the provider-specific adapter before normalization. Treat CRM IDs as opaque, not numbers to parse or phone numbers to estimate.

The timestamp must include a timezone; the optional phone must already be in E.164 format. For optional fields, an absent value is omitted. An empty tag list is explicit; a missing list is not proof the lead has no tags. Unknown event types, invalid fields or missing event IDs fail validation. If a vendor has no event ID, the vendor adapter must define a stable ID using a documented immutable event or record revision. Do not use the lead ID alone, a random UUID, or the delivery time: webhook retries must stay identifiable without collapsing distinct updates.

## The n8n boundary

1. Authenticate the vendor request first (a signature, a configured webhook credential, or a trusted gateway). Select the provider mapping from workflow configuration, not from fields the sender controls.
2. Normalize one verified event using the module at a trusted ingress service, or implement the same mapping in a Code node on the self-hosted n8n side. An ES module is not itself an importable workflow. Do not enable arbitrary module execution on a public webhook just to load it.
3. Send only the mapped envelope to the orchestrator. Keep tenant identity in trusted route or credential context, and deduplicate by tenant, provider and event ID. Treat repeat updates or foreign references as no-ops. Avoid logging raw payloads; a canonical event can still contain a real name or phone.
4. Fetch the current lead before outreach or a tag change. Webhook timestamps, assignments and tags can be stale. A missing record, an ambiguous match or inability to confirm authorization must not allow a send. Preserve the human-attendance and opt-out gates when changing a vendor.

## Provider methods used after intake

The optional `assertCrmProvider` helper checks that a provider implementation supplies the required methods. Implement these in n8n HTTP nodes or a separate provider module using credentials configured at deployment. The signatures below describe the port, not a built-in universal HTTP client.

| Required method | Behavior |
| --- | --- |
| `getLead({ leadRef })` | Read the current lead, including owner, status and tag references. Report not found separately from authentication and temporary failures. |
| `listTags()` | Resolve configured policy labels into provider tag references. Do not guess when multiple tags have the same label. |
| `changeTags({ leadRef, add, remove, operationId, expectedRevision? })` | Add or remove only the specified tags. Keep unrelated tags, use revision preconditions where supported, and re-read to confirm. No blind replacement from a webhook snapshot. |
| `appendMessage({ leadRef, conversationRef?, direction, text, occurredAt, messageRef, operationId })` | Record a message in CRM history. This is audit sync, not another send. Deduplicate on a stable operation ID. |

For WhatsApp messages that arrive without an existing lead, pass `{ directWhatsApp: true }` to require these additional methods:

| Additional method | Behavior |
| --- | --- |
| `findLeadsByPhone({ phone })` | Look for leads on the same tenant/account. Do not silently pick the first contact when results are ambiguous. |
| `createLead({ phone, displayName?, source, operationId })` | Create a lead once, using the verified channel identity and a stable operation ID. |
| `assignLead({ leadRef, ownerRef, operationId, expectedRevision? })` | Apply the configured routing policy; confirm assignment before treating it as effective. |
| `listUsers()` | Resolve allowed owners and configured handoff targets inside the same tenant. Do not fall back to a real user from a different deployment. |

Tag names, routing defaults, URLs, credentials and webhook paths belong to the deployment, not the CRM mapper. For providers that cannot idempotently update history or tags, keep a delivery ledger and resolve uncertain outcomes by reading the CRM before retrying. Use HTTPS and the provider's credential mechanism for real requests.

```sh
node --test test/crm.test.mjs
```
