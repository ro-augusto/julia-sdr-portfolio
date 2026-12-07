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

## Lead ownership and duplicate events

**Lead ownership.** Waiting longer before a follow-up doesn't fix a stale CRM assignment. Júlia checks whether the lead is still eligible before sending one. If the lead writes back, that message is handled separately: it doesn't hand the conversation back to the AI. After a broker takes over, an automated acknowledgment may still be sent, but AI qualification stays off.

**Duplicate events.** A provider can retry a webhook without sending a new message. The [Node.js demo](core/ingress.mjs) filters repeats by account, source, provider and event ID. Its event store resets on restart. The [PostgreSQL demo](infra/schema.handoff.sql) stores event IDs and checks who owns the conversation before queuing a reply. The [WAHA tests](test/waha-demo.test.mjs) cover a separate case: when the server accepts a send but the device hasn't acknowledged it yet, the message stays pending rather than being sent again.

## Architecture and verification

![C2S and WAHA send events through Nginx to n8n. PostgreSQL stores conversation and delivery state.](docs/media/architecture.svg)

| Start here | What it verifies |
| --- | --- |
| `npm test` | 23 local checks covering adapters, replay, handoff, and delayed WAHA acknowledgment. No services or credentials. |
| [Docker handoff demo](docs/handoff.md) | Real n8n and PostgreSQL with synthetic events. The first reply is queued; replay and post-handoff messages add none. |
| [Operational lab](docs/operational-lab.md) | The exported workflow chain against mocked C2S, WAHA and model APIs. Includes fixed-time reactivation, audio fallback, and a seeded pgvector lookup. |
| [Infrastructure guide](docs/infrastructure.md) and [n8n reference](docs/n8n.md) | Compose, PostgreSQL/pgvector, Nginx and 14 inactive workflow exports. Not a production restore. |

`core/` and `adapters/` are the portable entry point. The [CRM](docs/crm.md) and [WhatsApp](docs/whatsapp.md) adapters map incoming payloads into a shared event shape. The production-derived workflows in `n8n/` still expect **C2S and WAHA** contracts: changing vendors means mapping identity, ownership and delivery behavior, not just swapping a URL. The lab does not validate real provider credentials, real speech recognition quality or the wall-clock schedule.
