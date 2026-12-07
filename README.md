# Júlia SDR

Júlia handles the first conversation with real-estate leads and passes it to a broker. The rule that matters most: **after a broker takes over, a new message must not queue an AI reply.** Retrying an event is not a reason to send a second reply, either.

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

## How it runs outside the demo

![C2S and WAHA send events through Nginx to n8n. PostgreSQL stores conversation and delivery state.](docs/media/architecture.svg)

The local Node demo normalizes provider payloads before applying conversation rules. The operational n8n workflows still expect **C2S and WAHA** payloads. To plug in another provider, adapt its event fields, lead ownership and outbound delivery. Changing the endpoint alone is not enough.

- [Docker handoff demo](HANDOFF-DEMO.md): n8n and PostgreSQL persist synthetic events and verify the reply block.
- [Operational lab](OPERATIONAL-LAB.md): runs the workflow chain against mock C2S, WAHA and model APIs.
- [Deployment and workflow reference](DEPLOYMENT-REFERENCE.md): Docker, PostgreSQL/pgvector and Nginx. The [14 exported workflows](OPERATIONAL-WORKFLOWS.md) are inactive by default and contain no production credentials or records.
- Adapter contracts: [CRM](docs/crm.md) and [WhatsApp](docs/whatsapp.md).
