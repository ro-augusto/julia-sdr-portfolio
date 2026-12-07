import { createServer } from 'node:http';
import { readFileSync, writeFileSync } from 'node:fs';
import assert from 'node:assert/strict';

const mode = process.argv[2];
const endpoint = 'http://fixture:3030';
const leadId = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const sellerId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const tagIds = { 'Atendimento IA': 'cccccccccccccccccccccccccccccccc',
  'Atendimento Humano': 'dddddddddddddddddddddddddddddddd' };
const phone = '5511990000000';
const flowId = i => 'JuliaSdrFlow' + String(i).padStart(4, '0');
const published = [1, 2, 3, 6, 7, 8, 11, 13].map(flowId);
const audioText = 'Gostaria de informações sobre a visita.';
const catalogQuestion = 'Qual é a metragem do Edifício Horizonte?';
const catalogReply = 'O Edifício Horizonte tem 73 m², segundo o catálogo.';
const embedding = [1, 0, 0];

function wav() {
  const audio = Buffer.alloc(44 + 1600);
  audio.write('RIFF'); audio.writeUInt32LE(audio.length - 8, 4);
  audio.write('WAVEfmt ', 8); audio.writeUInt32LE(16, 16);
  audio.writeUInt16LE(1, 20); audio.writeUInt16LE(1, 22);
  audio.writeUInt32LE(8000, 24); audio.writeUInt32LE(16000, 28);
  audio.writeUInt16LE(2, 32); audio.writeUInt16LE(16, 34);
  audio.write('data', 36); audio.writeUInt32LE(audio.length - 44, 40);
  return audio;
}

if (mode === 'prepare') {
  const [dir] = process.argv.slice(3);
  const flows = JSON.parse(readFileSync(new URL('./n8n-operational-reference.json', import.meta.url), 'utf8'));
  const bindings = JSON.parse(readFileSync(new URL('./n8n-credential-bindings.json', import.meta.url), 'utf8'));
  const bind = new Map(bindings.map(b => ['Júlia | ' + b.workflow + '\0' + b.node, b.types]));
  const credentials = {
    postgres: { host: 'postgres', port: 5432, database: 'julia_lab', user: 'julia_lab', password: 'local-fixture-only', ssl: 'disable' },
    httpBearerAuth: { token: 'fake-crm-token' },
    httpHeaderAuth: { name: 'X-Api-Key', value: 'fake-wa-token' },
    openAiApi: { apiKey: 'fake-model-token', url: endpoint + '/v1' },
  };
  const ref = type => ({ id: 'JuliaLab-' + type, name: 'Julia Lab ' + type });
  for (const f of flows) {
    assert.equal(f.active, false);
    for (const n of f.nodes) {
      const type = n.type.split('.').at(-1);
      if (f.id === flowId(7) && type === 'scheduleTrigger') {
        // Expose only on the isolated network so the test can drive a tick explicitly.
        n.type = 'n8n-nodes-base.webhook';
        n.typeVersion = 2;
        n.webhookId = '3ce534a0-bc6b-40c4-a382-4e800b600d70';
        n.parameters = { httpMethod: 'POST', path: 'lab-reactivation', responseMode: 'lastNode' };
      } else if (['scheduleTrigger', 'manualTrigger', 'formTrigger'].includes(type)) n.disabled = true;
      if (n.parameters.jsCode?.includes('America/Sao_Paulo')) {
        // Fix the business hour, without changing Date.now() or elapsed time checks.
        n.parameters.jsCode = 'const Intl={DateTimeFormat:class { format(){return "12";} }};\n'
          + n.parameters.jsCode;
      }
      if (type === 'webhook') n.parameters.responseMode = 'lastNode';
      if (['lmChatOpenAi', 'embeddingsOpenAi'].includes(type)) {
        n.parameters.options ??= {};
        n.parameters.options.baseURL = endpoint + '/v1';
        if (type === 'lmChatOpenAi') {
          n.parameters.model = {
            __rl: true, mode: 'id', value: /decisor/i.test(n.name) ? 'fixture-router' : 'fixture-agent',
          };
          n.parameters.useResponsesApi = false;
        }
      }
      const types = bind.get(f.name + '\0' + n.name);
      if (types) n.credentials = Object.fromEntries(types.map(t => {
        assert.ok(credentials[t], t);
        return [t, ref(t)];
      }));
      const params = JSON.stringify(n.parameters)
        .replaceAll('https://crm.example.invalid', endpoint)
        .replaceAll('http://whatsapp.example.invalid:3000', endpoint)
        .replaceAll('https://model.example.invalid', endpoint)
        .replaceAll('https://n8n.example.invalid', 'http://n8n:5678');
      for (const [, host] of params.matchAll(/https?:\/\/([a-zA-Z0-9_.:-]+)/g)) assert.ok(['fixture:3030','n8n:5678'].includes(host), n.name);
      n.parameters = JSON.parse(params);
    }
  }
  writeFileSync(dir + '/credentials.json', JSON.stringify(Object.entries(credentials).map(([type, data]) => ({
    ...ref(type), type, data,
  }))), { mode: 0o600 });
  writeFileSync(dir + '/workflows.json', JSON.stringify(flows));
  console.log(published.join(' '));
}

if (mode === 'serve') {
  let created = new Date().toISOString();
  const tags = new Set();
  const journal = { model: [], sends: [], history: [], tagChanges: [], transcriptions: [], embeddings: [], unexpected: [] };
  const lead = () => ({ id: leadId, attributes: {
    customer: { name: 'Lead fictício', phone_global: phone },
    seller: { id: sellerId, name: 'Corretor de teste' },
    created_at: created, updated_at: created,
    tags: [...tags].map(name => ({ name })), product: { description: 'Imóvel fictício' },
    lead_status: { name: 'Em atendimento' },
  } });
  const send = (res, payload, status = 200) => {
    res.writeHead(status, { 'content-type': 'application/json' });
    res.end(JSON.stringify(payload));
  };
  createServer(async (req, res) => {
    const path = new URL(req.url, endpoint).pathname;
    const chunks = [];
    for await (const x of req) chunks.push(x);
    const raw = Buffer.concat(chunks);
    let body = {};
    try { if (raw.length) body = JSON.parse(raw); } catch {}
    const bad = () => {
      journal.unexpected.push(req.method + ' ' + path);
      send(res, { error: 'Unknown fixture route or credential' }, 404);
    };
    if (path === '/__fixture/state') return send(res, { ...journal, tags: [...tags] });
    if (path === '/__fixture/new-lead') {
      created = new Date().toISOString();
      return send(res, { hook_action: 'on_create_lead', data: lead() });
    }
    if (path.startsWith('/integration/')) {
      if (req.headers.authorization !== 'Bearer fake-crm-token') return bad();
      if (req.method === 'GET' && path === '/integration/leads') return send(res, { data: [lead()] });
      if (req.method === 'GET' && path === '/integration/leads/' + leadId) return send(res, { success: true, data: lead() });
      if (req.method === 'GET' && path === '/integration/tags') return send(res, { data: Object.entries(tagIds).map(([name,id])=>({id,attributes:{name,enabled:true}})) });
      if (req.method === 'POST' && path.endsWith('/create_message')) {
        journal.history.push(body);
        return send(res, { success: true, data: { id: leadId } });
      }
      if (req.method === 'POST' && /\/(create|remove)_tag$/.test(path)) {
        const identifier = body.tag_id ?? body.tagId ?? body.id ?? body.data?.id;
        const name = Object.keys(tagIds).find(k => tagIds[k] === identifier);
        if (!name) return bad();
        if (path.endsWith('/create_tag')) tags.add(name); else tags.delete(name);
        journal.tagChanges.push([path.split('/').at(-1), name]);
        return send(res, { success: true, data: lead() });
      }
    }
    if (path === '/api/sendText' && req.method === 'POST' && req.headers['x-api-key'] === 'fake-wa-token') {
      if (!new RegExp('^'+phone+'@c\\.us$').test(body.chatId) || !body.text || body.session !== 'Julia') return bad();
      journal.sends.push(body);
      return send(res, { id: 'lab-send-' + journal.sends.length });
    }
    // Existing WAHA ingress checks the payload against the provider's stored message.
    const original = path.match(/^\/api\/Julia\/chats\/([^/]+)\/messages\/(lab-inbound-[12]|lab-audio-(?:valid|invalid)|lab-catalog)$/);
    if (original && req.method === 'GET' && req.headers['x-api-key'] === 'fake-wa-token') {
      const id = original[2];
      const audio = id.startsWith('lab-audio-');
      return send(res, { id, from: phone + '@c.us', fromMe: false, body: inboundText(id),
        timestamp: Math.floor(Date.now()/1000), hasMedia: audio,
        ...(audio && { type: 'ptt', media: { mimetype: 'audio/wav', url: endpoint + '/api/files/Julia/' + id + '.wav' } }),
      });
    }
    if (/^\/api\/files\/Julia\/lab-audio-(valid|invalid)\.wav$/.test(path) &&
        req.method === 'GET' && req.headers['x-api-key'] === 'fake-wa-token') {
      res.writeHead(200, {'content-type':'audio/wav'});
      return res.end(path.endsWith('-valid.wav') ? wav() : Buffer.alloc(64));
    }
    if (path === '/v1/audio/transcriptions' && req.method === 'POST' &&
        req.headers.authorization === 'Bearer fake-model-token') {
      const multipart = raw.toString('latin1');
      if (!req.headers['content-type']?.startsWith('multipart/form-data;') ||
          !multipart.includes('name="model"') || !multipart.includes('gpt-transcribe') ||
          !multipart.includes('name="file"; filename="nota-de-voz.wav"') || !raw.includes(wav())) return bad();
      journal.transcriptions.push('validated-wav');
      return send(res, {text: audioText});
    }
    if (path === '/v1/embeddings' && req.method === 'POST' &&
        req.headers.authorization === 'Bearer fake-model-token') {
      const queries = Array.isArray(body.input) ? body.input : [body.input];
      if (!queries.length || !queries.every(q => typeof q === 'string' && q.includes('Edifício Horizonte'))) return bad();
      const bytes = Buffer.alloc(embedding.length * 4);
      embedding.forEach((value,i)=>bytes.writeFloatLE(value,i*4));
      const encoded = body.encoding_format === 'base64' ? bytes.toString('base64') : embedding;
      journal.embeddings.push(...queries);
      return send(res, {object:'list',model:body.model,
        data:queries.map((_, index)=>({object:'embedding',index,embedding:encoded})),
        usage:{prompt_tokens:5,total_tokens:5}});
    }
    if (['/v1/chat/completions','/v1/responses'].includes(path) && req.method === 'POST' && req.headers.authorization === 'Bearer fake-model-token') {
      const inputs = typeof body.input === 'string' ? [body.input]
        : (body.input ?? body.messages ?? []).filter(m=>m.role==='user')
          .flatMap(m=>Array.isArray(m.content) ? m.content.map(c=>c.text) : [m.content]);
      const message = inputs.map(x=>{ try { return JSON.parse(x); } catch { return null; } })
        .findLast(x=>x && (Object.hasOwn(x,'message') || Object.hasOwn(x,'messages'))) ?? {};
      const router = body.model === 'fixture-router';
      const handoff = !router && message.message === inboundText('lab-inbound-1');
      const catalog = !router && message.message === catalogQuestion;
      const hasDocument = catalog && message.tool_results?.some(t=>t.status === 'ok' &&
        JSON.stringify(t.documents).includes('73 m²'));
      const requests = catalog && !message.tool_results?.length;
      journal.model.push({ model: body.model, handoff, audio: message.message?.includes?.(audioText) ?? false,
        catalog: catalog ? (hasDocument ? 'found' : requests ? 'requested' : 'missing') : null });
      const content = JSON.stringify(router
        ? { action: 'keep', module_id: 'intake', reason: 'Continuar atendimento de teste' }
        : { reply: requests ? '' : hasDocument ? catalogReply
          : handoff ? 'Vou pedir ajuda ao corretor.' : 'Posso ajudar com uma dúvida sobre o imóvel?',
          handoff, tool_requests: requests ? [{capability_id:'search_properties',parameters:{query:catalogQuestion}}] : [],
          context_patch: {} });
      if (path === '/v1/responses') return send(res, {
        id:'resp_fixture_' + journal.model.length, object:'response', status:'completed',
        created_at:Math.floor(Date.now()/1000), model:body.model, error:null, incomplete_details:null,
        output:[{id:'msg_fixture_' + journal.model.length,type:'message',status:'completed',role:'assistant',
          content:[{type:'output_text',text:content,annotations:[],logprobs:[]}]}],
        usage:{input_tokens:10,input_tokens_details:{cached_tokens:0},output_tokens:10,
          output_tokens_details:{reasoning_tokens:0},total_tokens:20},
      });
      return send(res, { id:'fixture-chat-' + journal.model.length, object:'chat.completion',
        created:Math.floor(Date.now()/1000),model:body.model,
        choices:[{ index:0, message:{role:'assistant',content}, finish_reason:'stop' }],
        usage:{ prompt_tokens:10,completion_tokens:10,total_tokens:20 } });
    }
    return bad();
  }).listen(3030, '0.0.0.0');
}

function inboundText(id) {
  return ({'lab-inbound-1':'Quero falar com um corretor.',
    'lab-inbound-2':'Tenho uma dúvida depois do repasse.', 'lab-catalog':catalogQuestion})[id] ?? '';
}

function noItems(response, body) {
  if (response.status !== 500) return false;
  try { return JSON.parse(body).message === 'No item to return was found'; } catch { return false; }
}

if (mode === 'probe') {
  for (let attempt = 0; attempt < 35; attempt++) {
    const result = await fetch('http://n8n:5678/webhook/julia-crm-intake', {
      method: 'POST', headers: {'content-type': 'application/json'}, body: '{}',
      signal: AbortSignal.timeout(5000),
    });
    const details = await result.text();
    if (result.ok || noItems(result, details)) break;
    if (result.status !== 404 || !details.includes('not registered') || attempt === 34) {
      throw Error('Webhook readiness failed: ' + result.status + ' ' + details.slice(0, 500));
    }
    await new Promise(resolve => setTimeout(resolve, 2000));
  }
}
if (mode === 'event') {
  const step = process.argv[3];
  const init = step === 'crm';
  const tick = step === 'reactivation';
  const id = {handoff:'lab-inbound-1',after:'lab-inbound-2',audio:'lab-audio-valid',
    'audio-invalid':'lab-audio-invalid',catalog:'lab-catalog'}[step];
  assert.ok(init || tick || id, 'Unknown test event');
  const audio = id?.startsWith('lab-audio-');
  const payload = init ? await (await fetch(endpoint + '/__fixture/new-lead')).json() : tick ? {} : {
    event: 'message', session: 'Julia',
    payload:{ id, from:phone+'@c.us', fromMe:false, body:inboundText(id), hasMedia:!!audio,
      ...(audio && {type:'ptt',media:{mimetype:'audio/wav'}}), timestamp:Math.floor(Date.now()/1000) },
  };
  const path = init ? 'julia-crm-intake' : tick ? 'lab-reactivation' : 'sdr-whatsapp-v2';
  const res = await fetch('http://n8n:5678/webhook/' + path, {
    method:'POST', headers:{'content-type':'application/json'}, body:JSON.stringify(payload),
    signal:AbortSignal.timeout(90000),
  });
  const output = await res.text();
  if (!res.ok && !noItems(res, output)) throw Error('n8n webhook returned ' + res.status + ': ' + output.slice(0,1000));
}
if (mode === 'state') console.log(JSON.stringify(await (await fetch(endpoint+'/__fixture/state')).json()));
