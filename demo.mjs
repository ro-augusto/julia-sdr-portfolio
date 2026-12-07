import {pathToFileURL} from 'node:url';
import {normalizeCrmBatch} from './adapters/crm/index.mjs';
import {created, mapping} from './adapters/crm/example.mjs';
import {createWhatsAppMapper} from './adapters/whatsapp/index.mjs';
import {createIngress, memoryEventStore} from './core/ingress.mjs';
import policy from './core/policy.cjs';

export async function runDemo() {
  const eventStore = memoryEventStore();
  const leadsByConversation = new Map();
  const replies = [];
  const accountRef = 'example-account';

  const crm = createIngress({
    accountRef, eventStore,
    map: (records) => normalizeCrmBatch(records, mapping),
    processEvent: (event) => {
      if (event.conversationRef) leadsByConversation.set(event.conversationRef, {
        leadRef: event.leadRef, owner: 'ai',
      });
      return {leadRef: event.leadRef};
    },
  });

  const whatsapp = createIngress({
    accountRef, eventStore,
    map: createWhatsAppMapper({
      provider: 'example-messaging',
      isInboundDirect: (event) => event.kind === 'incoming' && event.channel === 'direct',
      get: {
        eventId: (event) => event.eventId, occurredAt: (event) => event.time,
        conversationRef: (event) => event.thread, messageId: (event) => event.message.id,
        kind: (event) => event.message.kind, text: (event) => event.message.text,
      },
    }),
    processEvent: (event) => {
      const lead = leadsByConversation.get(event.conversationRef);
      if (!lead) return {decision: 'unknown_lead'};
      if (lead.owner === 'human') return {leadRef: lead.leadRef, decision: 'blocked_human'};

      const facts = policy.dialoguePolicy([], event.message.text).latest_facts;
      const reply = facts.quartos
        ? `Entendi. Você procura um imóvel com ${facts.quartos} quartos. Qual região prefere?`
        : 'O que você procura em um imóvel?';
      replies.push(reply);
      return {leadRef: lead.leadRef, facts, reply, decision: 'queued_for_ai'};
    },
  });

  const message = {
    kind: 'incoming', channel: 'direct', eventId: 'msg-event-demo',
    time: '2025-01-20T14:30:00Z', thread: 'thread-demo',
    message: {id: 'msg-demo', kind: 'text', text: 'Na verdade quero 3 quartos'},
  };

  const [lead] = await crm([created]);
  const [conversation] = await whatsapp(message);
  const [replay] = await whatsapp(message);
  const record = leadsByConversation.get(message.thread);
  record.owner = 'human';
  const humanMessage = {
    ...message, eventId: 'msg-event-after-handoff',
    message: {...message.message, id: 'msg-after-handoff', text: 'Pode me mostrar as opções?'},
  };
  const [afterHandoff] = await whatsapp(humanMessage);
  return {lead, message: message.message.text, conversation, replay, owner: record.owner,
    humanMessage: humanMessage.message.text, afterHandoff, queuedReplies: replies.length};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  console.log(JSON.stringify(await runDemo(), null, 2));
}
