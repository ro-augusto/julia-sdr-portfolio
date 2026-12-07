# WhatsApp adapter

A webhook from a WhatsApp API is not a Júlia event yet. The adapter identifies an inbound 1:1 message and selects only the fields that Júlia uses. This keeps the gateway's session labels, response format, headers, and download URLs out of the workflow.

```js
import { createWhatsAppMapper } from '../adapters/whatsapp/index.mjs';

const mapEvent = createWhatsAppMapper({
  provider: 'demo-gateway',
  isInboundDirect: e => e.type === 'incoming' && e.direction === 'inbound' &&
    e.channel === 'direct' && e.sender === 'contact',
  get: {
    eventId: e => e.deliveryId,
    occurredAt: e => e.sentAt,
    conversationRef: e => e.threadId,
    messageId: e => e.message.id,
    kind: e => e.message.type,
    text: e => e.message.text,
    mediaRef: e => e.message.mediaId,
  },
});
```

`isInboundDirect` must explicitly establish that the message came from a real contact and is not a group, status update, outbound echo or delivery receipt. A provider that batches changes must pass each candidate message through its own filter and mapper. The mapper returns `null` for filtered events or unsupported message types. Invalid fields in a supported incoming message throw a validation error. An HTTP receiver should account for each case without leaking the payload in logs or returning it in errors.

Use the same `eventId` on every retry. If the API's ID is unique only inside a chat, scope it to the chat when mapping it. Keep separate adapter instances or distinct provider/account labels per account, and include tenant + provider/account + event ID in the receiver's deduplication key. Persist/queue the event atomically before acknowledging it. The mapper neither writes state nor deduplicates deliveries.

Use an ISO timestamp with a timezone. If the vendor sends an integer epoch, declare `epochUnit: 'seconds'` or `'milliseconds'`. Do not substitute a fresh timestamp each time the provider retries. Text is preserved as sent. For audio, the mapper accepts an opaque `mediaRef`, not a URL. If the provider supplies only a local address ID, keep it opaque and resolve it in the provider adapter when a CRM lookup requires a contact identifier. Never derive a phone number by stripping characters from an opaque chat ID.

## Wiring it up

1. At your receiving service, validate authentication/signatures over the original request as required by the gateway. Verify the receiving account and reject unsupported senders before mapping. Do not expose an unauthenticated n8n webhook.
2. Forward the canonical JSON event to a secured internal Júlia entry point. Use a small local Node handler importing the mapper, or port the equivalent functions into a Code node if your n8n setup does not support importing local modules. This module is not itself an HTTP handler or an n8n import.
3. Do lead resolution and deduplication in your integration layer. An optional `leadRef` must use the same CRM identifier namespace that your CRM connector uses. Treat the sender's chat ID and the CRM's lead ID as different things; establishing that connection is an adapter operation.
4. For replies, the provider implementation receives an authorized conversation reference, message body and your internal outbox idempotency key. It translates these into the provider's send API and returns an opaque provider message ID. A timeout or missing acceptance signal is an uncertain delivery, not permission to send again blindly. Delivery acknowledgments are handled separately from user messages.
5. For transcription, resolve the media reference using the configured provider account; apply size/type limits and never fetch a URL supplied directly by a contact.

The n8n/transport and CRM calls from a specific deployment are not part of this generic mapper. It was tested offline with two synthetic payload shapes. A new backend still needs the field mappings, webhook security, account binding and live integration checks for that vendor.
