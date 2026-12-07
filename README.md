# Júlia SDR

Júlia qualifies real-estate leads from a CRM or WhatsApp and hands the conversation to a broker. Two things make that less straightforward than a chatbot demo: a provider can deliver the same event twice, and the broker assigned to a lead can change while an automation is waiting to run.

This repository contains a reproducible local demo and an inactive reference of the n8n workflows. It does not include production data, credentials or provider accounts.

## Run it locally

```sh
npm run demo
npm test
```

Node.js 22 or newer. The demo uses fictional CRM and WhatsApp events, an in-memory store, and a reply template. It does not call a model or send messages.

## Walkthrough

**1. A lead arrives from the CRM.**

![The CRM adapter accepts lead-demo-42.](docs/media/01-crm.png)

**2. A WhatsApp message joins the same conversation.** The policy picks up the correction to three bedrooms. The demo queues one reply.

![A synthetic WhatsApp message changes the room count to three; one reply is queued.](docs/media/02-reply.png)

**3. The same event is delivered again.** The ingress recognizes the event ID and does not run the reply handler a second time.

![The replay returns duplicate; the reply count stays at one.](docs/media/03-replay.png)

**4. A broker takes over.**

![Conversation owner changes to human.](docs/media/04-handoff.png)

**5. The next message is still accepted.** It does not queue an AI reply. The final count is still one.

![A new inbound message is accepted with the decision blocked_human.](docs/media/05-blocked.png)

## Two decisions worth reviewing

**A reassignment is a change in ownership, not a reason to wait.** Delaying follow-ups would postpone the problem: the person assigned in the CRM could still be different when the next run starts. The operational flow checks whether the lead is still eligible before sending proactive follow-ups. A later message initiated by the lead is evaluated separately; it doesn't silently transfer ownership back to the assistant. After a human handoff, some operational paths can send a canned acknowledgment, but do not re-enter AI qualification.

**A replay should not run the handler again.** [The portable ingress](core/ingress.mjs) deduplicates by account, source, provider and event ID. Its store is in memory, so this guarantee is only for a local run. The [PostgreSQL handoff demo](infra/schema.handoff.sql) persists incoming events and checks conversation ownership before inserting an outbox record. The [WAHA acknowledgment fixture](test/waha-demo.test.mjs) covers a related case: a server accepting a send is not proof of delivery, so a delayed device acknowledgment is not a reason to resend.

## Architecture and verification

![C2S and WAHA send events through Nginx to n8n. PostgreSQL stores conversation and delivery state.](docs/media/architecture.svg)

| Start here | What it verifies |
| --- | --- |
| `npm test` | 23 local checks covering adapters, replay, handoff, and delayed WAHA acknowledgment. No services or credentials. |
| [Docker handoff demo](docs/handoff.md) | Real n8n and PostgreSQL with synthetic events. The first reply is queued; replay and post-handoff messages add none. |
| [Operational lab](docs/operational-lab.md) | The exported workflow chain against mocked C2S, WAHA and model APIs. Includes fixed-time reactivation, audio fallback, and a seeded pgvector lookup. |
| [Infrastructure guide](docs/infrastructure.md) and [n8n reference](docs/n8n.md) | Compose, PostgreSQL/pgvector, Nginx and 14 inactive workflow exports. Not a production restore. |

`core/` and `adapters/` are the portable entry point. The [CRM](docs/crm.md) and [WhatsApp](docs/whatsapp.md) adapters map incoming payloads into a shared event shape. The production-derived workflows in `n8n/` still expect **C2S and WAHA** contracts: changing vendors means mapping identity, ownership and delivery behavior, not just swapping a URL. The lab does not validate real provider credentials, real speech recognition quality or the wall-clock schedule.
