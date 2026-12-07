# n8n orchestration

Júlia uses n8n to coordinate the conversation rather than to define a public API for any single CRM. In production, the CRM opens or updates a lead, and WhatsApp brings in messages. n8n links the two to the same conversation, runs qualification, and hands off to a broker when appropriate. A conversation handed to a human stays out of the AI reply and reactivation paths. A separate scheduled path checks for eligible inactive conversations.

```mermaid
flowchart LR
    CRM[CRM lead event] --> Intake[n8n intake and routing]
    Chat[WhatsApp message] --> Intake
    Intake --> State[(Conversation state)]
    Intake --> Qualify[Qualification]
    Qualify --> Reply[Prepare reply]
    Qualify --> Handoff[Broker handoff]
    State --> FollowUp[Scheduled reactivation]
```

## Run the example

1. Download [n8n-inbox-demo.json](n8n-inbox-demo.json) and [import it from file](https://docs.n8n.io/workflows/export-import/) in a separate n8n instance.
2. Select **Execute workflow**. Open the **Route events** node's output.
3. The three items should show `register_lead`, `queue_qualification`, and `ignore_duplicate`, in that order.

The example uses a manual trigger and synthetic events. It does not open a webhook, call a provider, send a message, or write to a database. Duplicate tracking resets on each run. `queue_qualification` is a routing decision, not a call to a queue or language model. The runnable Node.js demo in the [main README](README.md) exercises the shared provider adapters and conversation policy separately.

This is not a production export. WAHA integration, PostgreSQL schema, Nginx configuration, and Docker deployment files are not included in this change.
