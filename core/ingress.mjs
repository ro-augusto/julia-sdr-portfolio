const types = {
  crm: new Set(['lead.created', 'lead.updated']),
  whatsapp: new Set(['message.received']),
};

const validId = (value) => typeof value === 'string' && value.trim() === value &&
  value.length > 0 && value.length <= 256 && !/[\x00-\x1f\x7f]/.test(value);

export function idempotencyKey(accountRef, event) {
  if (!validId(accountRef)) throw new TypeError('accountRef is required');
  if (event?.schemaVersion !== 1 || !Object.hasOwn(types, event.source) ||
      !types[event.source].has(event.type) || !validId(event.provider) ||
      !validId(event.eventId) || typeof event.occurredAt !== 'string' ||
      !Number.isFinite(Date.parse(event.occurredAt))) {
    throw new TypeError('Invalid normalized event');
  }
  if (event.source === 'crm' && (!validId(event.leadRef) || !event.lead ||
      typeof event.lead !== 'object' || Array.isArray(event.lead))) {
    throw new TypeError('CRM event requires a lead');
  }
  if (event.source === 'whatsapp' && (!validId(event.conversationRef) ||
      !validId(event.message?.id) || !['text', 'audio'].includes(event.message?.kind) ||
      (event.message.kind === 'text' && !(typeof event.message.text === 'string' && event.message.text.trim())) ||
      (event.message.kind === 'audio' && !validId(event.message.mediaRef)))) {
    throw new TypeError('WhatsApp event requires a conversation and a message');
  }
  return JSON.stringify([accountRef, event.source, event.provider, event.eventId]);
}

export function createIngress({map, accountRef, eventStore, processEvent}) {
  if (typeof map !== 'function' || !validId(accountRef) ||
      typeof eventStore?.runOnce !== 'function' || typeof processEvent !== 'function') {
    throw new TypeError('Ingress requires a mapper, account, store and handler');
  }
  return async function ingest(payload) {
    const mapped = await map(payload);
    const events = Array.isArray(mapped) ? mapped : mapped == null ? [] : [mapped];
    const entries = events.map((event) => [idempotencyKey(accountRef, event), event]);
    const results = [];
    for (const [key, event] of entries) {
      results.push(await eventStore.runOnce(key, () => processEvent(event, {accountRef})));
    }
    return results;
  };
}

// For local tests only. A deployed instance needs a durable inbox and outbox.
export function memoryEventStore() {
  const records = new Map();
  return {
    async runOnce(key, work) {
      if (records.has(key)) return {status: 'duplicate'};
      const job = Promise.resolve().then(work);
      records.set(key, job);
      try {
        return {status: 'accepted', result: await job};
      } catch (error) {
        records.delete(key);
        throw error;
      }
    },
  };
}
