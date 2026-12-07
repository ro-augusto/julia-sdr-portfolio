import test from 'node:test';
import assert from 'node:assert/strict';
import policy from '../core/policy.cjs';
import {createIngress, idempotencyKey, memoryEventStore} from '../core/ingress.mjs';

const e = {
  schemaVersion: 1, source: 'crm', provider: 'demo-crm', eventId: 'event-001',
  occurredAt: '2026-01-01T12:00:00Z', type: 'lead.created',
  leadRef: 'demo-lead', lead: {},
};

test('normalizes event identity without collisions across accounts or providers', () => {
  assert.notEqual(idempotencyKey('account-a', e), idempotencyKey('account-b', e));
  assert.notEqual(idempotencyKey('account-a', e), idempotencyKey('account-a', {...e, provider: 'other'}));
  assert.throws(() => idempotencyKey('account-a', {...e, source: '__proto__'}), /Invalid/);
});

test('rejects a malformed batch before processing any event', async () => {
  let calls = 0;
  const ingest = createIngress({map: (p) => p, accountRef: 'demo', eventStore: memoryEventStore(),
    processEvent: () => ++calls});
  await assert.rejects(ingest([e, {...e, eventId: ''}]), /Invalid/);
  assert.equal(calls, 0);
});

test('duplicate concurrent deliveries call the handler once', async () => {
  let calls = 0;
  const ingest = createIngress({map: (p) => p, accountRef: 'demo', eventStore: memoryEventStore(),
    processEvent: () => ++calls});
  const result = await Promise.all([ingest(e), ingest(e)]);
  assert.deepEqual(result.flat().map((x) => x.status).sort(), ['accepted', 'duplicate']);
  assert.equal(calls, 1);
});

test('allows retry after a failed handler and ignores an empty mapping', async () => {
  let calls = 0;
  const ingest = createIngress({map: (p) => p, accountRef: 'demo', eventStore: memoryEventStore(),
    processEvent: () => { if (++calls === 1) throw new Error('temporary'); return 'ok'; }});
  assert.deepEqual(await ingest(null), []);
  await assert.rejects(ingest(e), /temporary/);
  assert.equal((await ingest(e))[0].result, 'ok');
});

test('the extracted policy preserves the latest correction', () => {
  const state = policy.dialoguePolicy([{role:'user',content:'quero 2 quartos'}], 'na verdade 3 quartos');
  assert.equal(state.facts.quartos, 3);
  assert.ok(state.blocked_question_topics.includes('quartos'));
});

test('the extracted policy refuses an unapproved tool', () => {
  assert.throws(() => policy.authorize({capability_id:'mystery',parameters:{}}, [], 'recepcao', 1), /CAPABILITY_DENIED/);
});

test('the extracted router rejects nonexistent modules and takes the configured fallback', () => {
  const result = policy.route({action:'switch',module_id:'other',reason:'invalid'}, null, [{id:'recepcao'}], 'recepcao');
  assert.equal(result.module_id, 'recepcao');
  assert.equal(result.reason_code, 'invalid_decision');
});
