import test from 'node:test';
import assert from 'node:assert/strict';
import {runDemo} from '../demo.mjs';

test('CRM and WhatsApp fixtures reach the same lead and use the real conversation policy', async () => {
  const {lead, conversation, replay} = await runDemo();
  assert.equal(lead.status, 'accepted');
  assert.equal(conversation.status, 'accepted');
  assert.equal(conversation.result.leadRef, lead.result.leadRef);
  assert.equal(conversation.result.facts.quartos, 3);
  assert.equal(replay.status, 'duplicate');
});

test('a replay and a new message after handoff do not queue a second reply', async () => {
  const {conversation, replay, owner, afterHandoff, queuedReplies} = await runDemo();
  assert.match(conversation.result.reply, /3 quartos/);
  assert.equal(replay.status, 'duplicate');
  assert.equal(owner, 'human');
  assert.equal(afterHandoff.status, 'accepted');
  assert.equal(afterHandoff.result.decision, 'blocked_human');
  assert.equal(afterHandoff.result.reply, undefined);
  assert.equal(queuedReplies, 1);
});
