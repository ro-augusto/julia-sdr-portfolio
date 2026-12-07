const MAX_REF = 240;
const REF = /^[A-Za-z0-9@._:%+=~-]+$/u;
const MEDIA_REF = /^[A-Za-z0-9@._%+=~-]+$/u;
const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?(?:Z|[+-]\d{2}:\d{2})$/u;

function ref(value, field, pattern = REF) {
  if (typeof value !== 'string' || value.length > MAX_REF || !pattern.test(value)) {
    throw new TypeError(`WhatsApp adapter: invalid ${field}`);
  }
  return value;
}

function timestamp(value, epochUnit) {
  let ms;
  if (typeof value === 'number' && Number.isSafeInteger(value) && epochUnit) {
    ms = value * (epochUnit === 'seconds' ? 1000 : 1);
  } else if (typeof value === 'string' && ISO.test(value)) {
    ms = Date.parse(value);
  }
  if (!Number.isFinite(ms) || ms <= 0 || ms >= Date.UTC(9999, 11, 31)) {
    throw new TypeError('WhatsApp adapter: invalid occurredAt');
  }
  return new Date(ms).toISOString();
}

export function createWhatsAppMapper(config) {
  const { provider, isInboundDirect, get, epochUnit } = config ?? {};
  if (typeof provider !== 'string' || !/^[a-z0-9][a-z0-9._-]{0,63}$/u.test(provider)) {
    throw new TypeError('WhatsApp adapter: invalid provider');
  }
  if (typeof isInboundDirect !== 'function' ||
      ['eventId', 'occurredAt', 'conversationRef', 'messageId', 'kind'].some(key =>
        typeof get?.[key] !== 'function')) {
    throw new TypeError('WhatsApp adapter: missing event filter or field mappings');
  }
  for (const key of ['leadRef', 'text', 'mediaRef']) {
    if (get[key] !== undefined && typeof get[key] !== 'function') {
      throw new TypeError(`WhatsApp adapter: invalid ${key} mapping`);
    }
  }
  if (epochUnit !== undefined && !['seconds', 'milliseconds'].includes(epochUnit)) {
    throw new TypeError('WhatsApp adapter: invalid epochUnit');
  }

  return function mapWhatsAppEvent(payload) {
    if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
      throw new TypeError('WhatsApp adapter: expected an event object');
    }
    if (isInboundDirect(payload) !== true) return null;

    const kind = get.kind(payload);
    if (!['text', 'audio'].includes(kind)) return null;
    const text = get.text?.(payload);
    const message = { id: ref(get.messageId(payload), 'message.id'), kind };
    if (kind === 'text' && (typeof text !== 'string' || !text.trim())) {
      throw new TypeError('WhatsApp adapter: a text message requires text');
    }
    if (text !== undefined && text !== null) {
      if (typeof text !== 'string' || text.length > 16000) {
        throw new TypeError('WhatsApp adapter: invalid message.text');
      }
      if (text.trim()) message.text = text;
    }
    if (kind === 'audio') message.mediaRef = ref(get.mediaRef?.(payload), 'message.mediaRef', MEDIA_REF);

    const event = {
      schemaVersion: 1,
      source: 'whatsapp',
      provider,
      eventId: ref(get.eventId(payload), 'eventId'),
      occurredAt: timestamp(get.occurredAt(payload), epochUnit),
      conversationRef: ref(get.conversationRef(payload), 'conversationRef'),
      type: 'message.received',
      message,
    };
    const leadRef = get.leadRef?.(payload);
    if (leadRef !== undefined && leadRef !== null) event.leadRef = ref(leadRef, 'leadRef');
    return event;
  };
}
