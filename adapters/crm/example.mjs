export const mapping = {
  provider: 'example-crm',
  fields: {
    type: ['event'],
    eventId: ['event_id'],
    occurredAt: ['timestamp'],
    leadRef: ['record', 'id'],
    conversationRef: ['record', 'conversation'],
    displayName: ['record', 'name'],
    phone: ['record', 'phone'],
    ownerRef: ['record', 'owner'],
    propertyRef: ['record', 'property'],
    tags: ['record', 'tag_ids']
  },
  eventTypes: { created: 'lead.created', updated: 'lead.updated' }
};

export const created = {
  event: 'created',
  event_id: 'event-demo-001',
  timestamp: '2025-01-20T10:30:00-03:00',
  record: {
    id: 'lead-demo-42',
    conversation: 'thread-demo',
    name: 'Lead de exemplo',
    owner: 'owner-demo',
    tag_ids: ['tag-demo']
  }
};
