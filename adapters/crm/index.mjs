const allowedEvents = new Set(['lead.created', 'lead.updated']);
const blockedKeys = new Set(['__proto__', 'constructor', 'prototype']);
const missing = Symbol('missing');

function invalid(field) {
  return new TypeError('Invalid CRM adapter field: ' + field);
}

function getField(record, path, field) {
  if (path === undefined) return missing;
  if (!Array.isArray(path) || !path.length || path.length > 12 ||
      path.some((key) => typeof key !== 'string' || !key.length || blockedKeys.has(key))) {
    throw invalid(field + ' path');
  }
  let value = record;
  for (const key of path) {
    if (value === null || typeof value !== 'object') return missing;
    const property = Object.getOwnPropertyDescriptor(value, key);
    if (!property || !Object.hasOwn(property, 'value')) return missing;
    value = property.value;
  }
  return value;
}

function string(field, value, { optional = false, max = 200 } = {}) {
  if (optional && (value === missing || value === null || value === undefined)) return undefined;
  if (typeof value !== 'string' || !value || value.length > max ||
      value.trim() !== value || /[\u0000-\u001f\u007f]/.test(value)) throw invalid(field);
  return value;
}

function timestamp(value) {
  const timestamp = string('occurredAt', value, { max: 40 });
  const parts = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,9})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$/.exec(timestamp);
  if (!parts || !Number.isFinite(Date.parse(timestamp))) throw invalid('occurredAt');
  const [, yr, mon, day, hr, min, sec] = parts.map(Number);
  const days = [31, yr % 4 === 0 && (yr % 100 !== 0 || yr % 400 === 0) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  if (!yr || !mon || mon > 12 || !day || day > days[mon - 1] || hr > 23 || min > 59 || sec > 59) {
    throw invalid('occurredAt');
  }
  return new Date(timestamp).toISOString();
}

function tagRefs(record, path) {
  const value = getField(record, path, 'tags');
  if (value === missing || value === null) return undefined;
  if (!Array.isArray(value) || value.length > 100) throw invalid('tags');
  return [...new Set(value.map((ref) => string('tag reference', ref)))];
}

/** Map one authenticated CRM event; composition and retries belong to the caller. */
export function normalizeCrmEvent(record, { provider, fields, eventTypes } = {}) {
  if (!record || typeof record !== 'object' || Array.isArray(record)) throw invalid('record');
  if (!fields || typeof fields !== 'object' || !eventTypes || typeof eventTypes !== 'object') {
    throw invalid('configuration');
  }
  const providerRef = string('provider', provider, { max: 64 });
  if (!/^[a-z0-9][a-z0-9_-]*$/.test(providerRef)) throw invalid('provider');
  const field = (name) => getField(record, fields[name], name);
  const event = string('type', field('type'));
  const type = Object.hasOwn(eventTypes, event) ? eventTypes[event] : undefined;
  if (!allowedEvents.has(type)) throw invalid('type');
  const lead = {};
  for (const key of ['displayName', 'phone', 'ownerRef', 'propertyRef']) {
    const value = string(key, field(key), { optional: true });
    if (value === undefined) continue;
    if (key === 'phone' && !/^\+[1-9]\d{1,14}$/.test(value)) throw invalid('phone');
    lead[key] = value;
  }
  const tags = tagRefs(record, fields.tags);
  if (tags !== undefined) lead.tags = tags;
  const output = {
    schemaVersion: 1,
    source: 'crm',
    provider: providerRef,
    eventId: string('eventId', field('eventId')),
    occurredAt: timestamp(field('occurredAt')),
    leadRef: string('leadRef', field('leadRef')),
    type,
    lead
  };
  const conversationRef = string('conversationRef', field('conversationRef'), { optional: true });
  if (conversationRef !== undefined) output.conversationRef = conversationRef;
  return output;
}

const readAndSync = ['getLead', 'listTags', 'changeTags', 'appendMessage'];
const directIntake = ['findLeadsByPhone', 'createLead', 'assignLead', 'listUsers'];

export function assertCrmProvider(provider, { directWhatsApp = false } = {}) {
  if (!provider || typeof provider !== 'object') throw invalid('CRM provider');
  for (const method of directWhatsApp ? [...readAndSync, ...directIntake] : readAndSync) {
    if (typeof provider[method] !== 'function') throw invalid('CRM provider ' + method);
  }
  return provider;
}

export function normalizeCrmBatch(records, mapping) {
  if (!Array.isArray(records) || !records.length || records.length > 1000) throw invalid('records');
  return Array.from(records, (record, index) => {
    try {
      return normalizeCrmEvent(record, mapping);
    } catch (cause) {
      if (!(cause instanceof TypeError)) throw cause;
      throw new TypeError('Invalid CRM record at index ' + index + ': ' + cause.message, { cause });
    }
  });
}
