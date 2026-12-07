import test from 'node:test';
import assert from 'node:assert/strict';
import { assertCrmProvider, normalizeCrmBatch, normalizeCrmEvent } from '../adapters/crm/index.mjs';
import { created, mapping } from '../adapters/crm/example.mjs';

test('maps a nested CRM webhook and discards unmapped fields', () => {
  const event = { ...created, unrelated: 'never copied', record: { ...created.record, notes: 'never copied' } };
  assert.deepEqual(normalizeCrmEvent(event, mapping), {
    schemaVersion: 1, source: 'crm', provider: 'example-crm', eventId: 'event-demo-001',
    occurredAt: '2025-01-20T13:30:00.000Z', leadRef: 'lead-demo-42', type: 'lead.created',
    conversationRef: 'thread-demo', lead: { displayName: 'Lead de exemplo', ownerRef: 'owner-demo', tags: ['tag-demo'] }
  });
});

test('works with a different envelope and mapping and preserves an explicit empty tag list', () => {
  const event = { meta: { action: 'change', key: 'event-demo-002', at: '2025-01-21T09:00:00Z' }, contact: ['lead-1', [], '+12025550109'] };
  const otherMapping = {
    provider: 'another-crm', eventTypes: { change: 'lead.updated' },
    fields: { type: ['meta', 'action'], eventId: ['meta', 'key'], occurredAt: ['meta', 'at'], leadRef: ['contact', '0'], tags: ['contact', '1'], phone: ['contact', '2'] }
  };
  assert.deepEqual(normalizeCrmEvent(event, otherMapping), {
    schemaVersion: 1, source: 'crm', provider: 'another-crm', eventId: 'event-demo-002', occurredAt: '2025-01-21T09:00:00.000Z',
    leadRef: 'lead-1', type: 'lead.updated', lead: { phone: '+12025550109', tags: [] }
  });
});

test('fails closed on missing identifiers, unknown events, ambiguous/invalid dates and unnormalized phones', () => {
  for (const [event, error] of [
    [{ ...created, event_id: undefined }, /eventId/],
    [{ ...created, event: 'deleted' }, /type/],
    [{ ...created, timestamp: '2025-01-20T10:00:00' }, /occurredAt/],
    [{ ...created, timestamp: '2025-02-30T10:00:00Z' }, /occurredAt/],
    [{ ...created, record: { ...created.record, phone: '2025550109' } }, /phone/]
  ]) assert.throws(() => normalizeCrmEvent(event, mapping), error);
});

test('configuration owns provider; mapper ignores input provider and refuses inherited or accessor properties', () => {
  assert.equal(normalizeCrmEvent({ ...created, provider: 'untrusted-provider' }, mapping).provider, 'example-crm');
  const inherited = Object.assign(Object.create({ event_id: 'inherited' }), { ...created });
  delete inherited.event_id;
  assert.throws(() => normalizeCrmEvent(inherited, mapping), /eventId/);
  const accessor = { ...created };
  Object.defineProperty(accessor, 'event_id', { get() { throw Error('do not execute getters'); } });
  assert.throws(() => normalizeCrmEvent(accessor, mapping), /eventId/);
  assert.throws(() => normalizeCrmEvent(created, {
    ...mapping, fields: { ...mapping.fields, leadRef: ['constructor', 'name'] }
  }), /leadRef path/);
});

test('provider declares opt-in direct WhatsApp lead capabilities', () => {
  const stub = () => {};
  const crm = { getLead: stub, listTags: stub, changeTags: stub, appendMessage: stub };
  assert.equal(assertCrmProvider(crm), crm);
  assert.throws(() => assertCrmProvider(crm, { directWhatsApp: true }), /findLeadsByPhone/);
  assert.equal(assertCrmProvider({
    ...crm, findLeadsByPhone: stub, createLead: stub, assignLead: stub, listUsers: stub
  }, { directWhatsApp: true }).getLead, stub);
});

test('batch maps every record in order and cannot silently skip an invalid record', () => {
  const next = { ...created, event: 'updated', event_id: 'event-demo-003' };
  assert.deepEqual(normalizeCrmBatch([created, next], mapping).map((row) => row.eventId), [
    'event-demo-001', 'event-demo-003'
  ]);
  assert.throws(() => normalizeCrmBatch([created, { ...next, event_id: '' }], mapping),
    /index 1: Invalid CRM adapter field: eventId/);
  assert.throws(() => normalizeCrmBatch([created, , next], mapping), /index 1/);
});
