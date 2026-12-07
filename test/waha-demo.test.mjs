import assert from 'node:assert/strict';
import test from 'node:test';
import { applyWahaAck, createWahaTextMapper } from '../adapters/whatsapp/waha-demo.mjs';

const session = 'demo';
const message = { event: 'message', session, payload: {
  id: 'inbound-example', from: '123@lid', fromMe: false, hasMedia: false,
  body: 'Two bedrooms, please.', timestamp: 1760000000,
}};
const accepted = { session, providerId: 'outbound-example', state: 'awaiting_device' };
const ack = rank => ({
  event: 'message.ack', session,
  payload: { id: accepted.providerId, fromMe: true, ack: rank },
});

test('maps direct WAHA text into the shared event shape', () => {
  const map = createWahaTextMapper(session);
  const event = map(message);
  assert.equal(event.type, 'message.received');
  assert.equal(event.conversationRef, '123@lid');
  assert.equal(event.eventId, map(message).eventId);
  assert.equal(event.message.text, message.payload.body);
  assert.equal(event.occurredAt, '2025-10-09T08:53:20.000Z');
});

test('ignores groups, messages sent by the account and other sessions', () => {
  const map = createWahaTextMapper(session);
  assert.equal(map({ ...message, session: 'other' }), null);
  assert.equal(map({ ...message, payload: { ...message.payload, from: '123@g.us' } }), null);
  assert.equal(map({ ...message, payload: { ...message.payload, fromMe: true } }), null);
});

test('server acceptance is not delivery; late device ACK confirms it without a resend', () => {
  const waiting = applyWahaAck(accepted, ack(1));
  assert.equal(waiting, accepted);
  const delivered = applyWahaAck(waiting, ack(2));
  assert.equal(delivered.state, 'delivered');
  assert.equal(applyWahaAck(delivered, ack(2)), delivered);
  assert.equal(applyWahaAck(delivered, ack(1)), delivered);
  assert.equal(applyWahaAck(delivered, ack(-1)), delivered);
});

test('matches both session and outbound ID, and marks confirmed failures for review', () => {
  assert.equal(applyWahaAck(accepted, { ...ack(2), session: 'other' }), accepted);
  assert.equal(applyWahaAck(accepted, { ...ack(2), payload: { ...ack(2).payload, id: 'other' } }), accepted);
  assert.equal(applyWahaAck(accepted, ack(-1)).state, 'needs_review');
});
