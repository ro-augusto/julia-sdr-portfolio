import test from 'node:test';
import assert from 'node:assert/strict';
import { createWhatsAppMapper } from '../adapters/whatsapp/index.mjs';

const config = {
  provider: 'business-gateway-demo',
  isInboundDirect: event => event.topic === 'incoming' && event.kind === 'direct' &&
    event.direction === 'inbound' && event.actor === 'contact',
  get: {
    eventId: event => event.dedupe,
    occurredAt: event => event.at,
    conversationRef: event => event.thread,
    messageId: event => event.data.id,
    kind: event => event.data.type,
    text: event => event.data.value,
    mediaRef: event => event.data.attachmentId,
    leadRef: event => event.crmRef,
  },
};

const input = {
  topic: 'incoming', kind: 'direct', direction: 'inbound', actor: 'contact',
  dedupe: 'event-demo-1', at: '2025-05-01T13:00:00-03:00', thread: 'thread-demo',
  data: {id: 'msg-demo-1', type: 'text', value: '  Quero visitar.  ', raw: 'not forwarded'},
  credential: 'never forwarded',
};

test('normalizes a text message without propagating unrelated payload data', () => {
  const map = createWhatsAppMapper(config);
  assert.deepEqual(map(input), {
    schemaVersion: 1, source: 'whatsapp', provider: 'business-gateway-demo',
    eventId: 'event-demo-1', occurredAt: '2025-05-01T16:00:00.000Z',
    conversationRef: 'thread-demo', type: 'message.received',
    message: {id: 'msg-demo-1', kind: 'text', text: '  Quero visitar.  '},
  });
  assert.deepEqual(map(input), map({...input}));
});

test('filters outbound echoes, status events, unknown direction, groups and unsupported media', () => {
  const map = createWhatsAppMapper(config);
  for (const change of [
    {actor: 'self'}, {topic: 'delivery'}, {direction: undefined}, {kind: 'group'},
    {data: {type: 'sticker'}},
  ]) assert.equal(map({...input, ...change}), null);
});

test('supports differently shaped providers and explicit epoch units', () => {
  const map = createWhatsAppMapper({
    provider: 'other-api',
    epochUnit: 'seconds',
    isInboundDirect: e => e.eventType === 'recv' && e.senderRole === 'customer' && e.scope === '1:1',
    get: {
      eventId: e => e.event.id, occurredAt: e => e.epoch, conversationRef: e => e.routing.chat,
      messageId: e => e.body.uid, kind: () => 'audio', mediaRef: e => e.body.asset,
      leadRef: e => e.routing.lead,
    },
  });
  assert.deepEqual(map({
    eventType: 'recv', senderRole: 'customer', scope: '1:1', event: {id: 'event-demo-2'},
    epoch: 1746115200, routing: {chat:'channel-demo', lead:'lead-demo'},
    body: {uid: 'voice-demo', asset: 'object-demo', downloadUrl: 'https://example.invalid/audio'},
  }), {
    schemaVersion: 1, source: 'whatsapp', provider: 'other-api',
    eventId: 'event-demo-2', occurredAt:'2025-05-01T16:00:00.000Z',
    conversationRef:'channel-demo', type:'message.received', leadRef:'lead-demo',
    message:{id:'voice-demo', kind:'audio', mediaRef:'object-demo'},
  });
});

test('rejects missing IDs, bad timestamps, empty text, and unsafe media URLs', () => {
  const map = createWhatsAppMapper(config);
  assert.throws(() => map({...input, dedupe:undefined}), /eventId/);
  assert.throws(() => map({...input, at:'2025-05-01T13:00:00'}), /occurredAt/);
  assert.throws(() => map({...input, data:{...input.data, value:' '}}), /requires text/);
  assert.throws(() => map({...input, data:{...input.data, type:'audio', attachmentId:'https://example.invalid/file'}}), /mediaRef/);
  assert.throws(() => createWhatsAppMapper({...config, isInboundDirect:undefined}), /missing event filter/);
});
