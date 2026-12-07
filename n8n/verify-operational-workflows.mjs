import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const source = process.argv[2] ?? new URL('./n8n-operational-reference.json', import.meta.url);
const raw = readFileSync(source, 'utf8');
const workflows = JSON.parse(raw);
assert.equal(workflows.length, 14);
assert.doesNotMatch(raw, /-----BEGIN .*PRIVATE KEY|\bsk-(?:proj-)?[a-z0-9_-]{16,}/i);
const ids = new Set(workflows.map(w => w.id));
assert.equal(ids.size, workflows.length);
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
let nodeCount = 0;
let links = 0;
for (const flow of workflows) {
  assert.equal(flow.active, false, flow.name);
  assert.ok(!flow.activeVersionId, flow.name);
  assert.equal(Object.keys(flow.pinData ?? {}).length, 0, flow.name);
  assert.ok(!flow.staticData || !Object.keys(flow.staticData).length, flow.name);
  assert.match(flow.id, /^JuliaSdrFlow\d{4}$/);
  const names = new Set(flow.nodes.map(n => n.name));
  assert.equal(names.size, flow.nodes.length, flow.name);
  nodeCount += flow.nodes.length;
  for (const node of flow.nodes) {
    assert.ok(!node.credentials || !Object.keys(node.credentials).length, node.name);
    const { workflowId, jsCode } = node.parameters;
    if (workflowId) {
      links++;
      assert.ok(ids.has(workflowId.value ?? workflowId), node.name);
    }
    if (typeof jsCode === 'string') new AsyncFunction(jsCode);
  }
  for (const [origin, groups] of Object.entries(flow.connections)) {
    assert.ok(names.has(origin), origin);
    for (const outputs of Object.values(groups)) {
      for (const index of outputs) {
        for (const connection of index ?? []) assert.ok(names.has(connection.node), connection.node);
      }
    }
  }
}
assert.equal(nodeCount, 213);
assert.equal(links, 11);
console.log('Verified 14 inactive workflows, 213 nodes and 11 internal calls.');
