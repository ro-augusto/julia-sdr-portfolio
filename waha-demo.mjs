import { createWhatsAppMapper } from './adapters/whatsapp/index.mjs';

export function createWahaTextMapper(session) {
  if (typeof session !== 'string' || !session) throw new TypeError('A WAHA session is required');
  return createWhatsAppMapper({
    provider: 'waha',
    epochUnit: 'seconds',
    isInboundDirect: ({ event, session: actual, payload }) =>
      event === 'message' && actual === session && payload?.fromMe === false &&
      /@(c\.us|lid)$/u.test(payload.from ?? '') && payload.hasMedia === false,
    get: {
      eventId: ({ payload }) => payload.id,
      occurredAt: ({ payload }) => payload.timestamp,
      conversationRef: ({ payload }) => payload.from,
      messageId: ({ payload }) => payload.id,
      kind: () => 'text',
      text: ({ payload }) => payload.body,
    },
  });
}

export function applyWahaAck(send, { event, session, payload } = {}) {
  if (event !== 'message.ack' || session !== send.session ||
      !send.providerId || payload?.id !== send.providerId || payload.fromMe !== true) return send;
  if (send.state === 'delivered') return send;
  if ([2, 3, 4].includes(payload.ack)) return { ...send, state: 'delivered' };
  if (payload.ack === -1) return { ...send, state: 'needs_review' };
  return send;
}
