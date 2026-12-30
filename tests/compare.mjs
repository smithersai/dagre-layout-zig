import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import dagre from 'dagre';

const exe = fileURLToPath(new URL('../zig-out/bin/dagre-layout', import.meta.url));
const card = { width: 240, height: 84, ranksep: 120, nodesep: 36, marginx: 24, marginy: 24 };
const workflow = { width: 220, height: 96, ranksep: 130, nodesep: 90, marginx: 32, marginy: 32 };
const canvas = { width: 228, height: 88, ranksep: 54, nodesep: 30, marginx: 48, marginy: 48 };
const odd = { width: 121, height: 77, ranksep: 31, nodesep: 12, marginx: 3, marginy: 5 };
const fixture = readFileSync(new URL('./force.json', import.meta.url));
assert.equal(createHash('sha256').update(fixture).digest('hex'),
  'f05b7a45484ded0420ab389eedbe1ce210414a94a02ea5f72c82d824fa8dae6b');
assert.equal(dagre.version, '0.8.5');
assert.equal(dagre.graphlib.version, '2.1.8');

function execute(request, status = 0) {
  const result = spawnSync(exe, [], {
    encoding: 'utf8',
    timeout: 15000,
    input: typeof request === 'string' ? request : JSON.stringify(request),
  });
  if (result.error) throw result.error;
  assert.equal(result.status, status, result.stderr);
  if (status !== 0) {
    assert.equal(result.stdout, '');
    assert.match(result.stderr, /^dagre-layout: /);
    return;
  }
  assert.equal(result.stderr, '');
  return JSON.parse(result.stdout);
}

function reference({ nodes, edges, width, height, exact = false, ...options }, rankdir = 'LR') {
  const graph = new dagre.graphlib.Graph();
  graph.setGraph({ ...options, rankdir });
  graph.setDefaultEdgeLabel(() => ({}));
  for (const id of nodes) graph.setNode(id, { width, height });
  for (const [from, to] of edges) graph.setEdge(from, to);
  dagre.layout(graph);
  const px = exact ? x => x : Math.round;
  return nodes.map(id => {
    const center = graph.node(id);
    return { x: px(center.x - width / 2), y: px(center.y - height / 2) };
  });
}

let comparisons = 0;
let points = 0;
let fractions = 0;
function compare(name, req, tb = false) {
  const expected = reference(req, tb ? 'TB' : 'LR');
  const input = tb ? {
    ...req, width: req.height, height: req.width, marginx: req.marginy, marginy: req.marginx,
  } : req;
  const result = execute(input);
  assert.ok(result.positions, name + ' unexpectedly requested fallback');
  const actual = tb ? result.positions.map(({ x, y }) => ({ x: y, y: x })) : result.positions;
  try {
    assert.deepEqual(actual, expected);
  } catch (err) {
    console.error(name, JSON.stringify(req));
    console.error('mismatches', expected.flatMap(({ x, y }, i) =>
      actual[i]?.x === x && actual[i]?.y === y ? [] : [[req.nodes[i], { x, y }, actual[i]]]).slice(0, 8));
    throw err;
  }
  ++comparisons;
  points += expected.length;
  fractions += expected.filter(p => !Number.isInteger(p.x) || !Number.isInteger(p.y)).length;
  return actual;
}

const { targets, edges: links } = JSON.parse(fixture);
const force = { ...card, nodes: targets.map(t => t.label), edges: links.map(e => [e.from, e.to]) };
assert.equal(force.nodes.length, 82);
assert.equal(force.edges.length, 94);
compare('GraphCard force', force);
const helper = '//src:__private_Overlay_4';
compare('GraphCard showPrivate', {
  ...force, nodes: [...force.nodes, helper],
  edges: [...force.edges, ['//src:typeCheck', helper], [helper, '//src:srcs']],
});
compare('cw-graph chain', {
  ...workflow, nodes: ['prepare', 'build', 'test', 'deploy'],
  edges: [['prepare', 'build'], ['build', 'test'], ['test', 'deploy']],
});

const topologies = [
  ['a', []],
  ['abcd', []],
  ['abcde', ['ab', 'cd']],
  ['dcba', ['ab', 'bc', 'cd']],
  ['abc', ['ab', 'ac']],
  ['abc', ['ac', 'bc']],
  ['abcd', ['ab', 'ac', 'bd', 'cd']],
  ['abcd', ['ab', 'ab', 'ac', 'ad']],
  ['abcde', ['ab', 'bc', 'ac', 'ad', 'de']],
  ['abcd', ['ac', 'ad', 'bc', 'bd']],
  ['54321', ['52', '53', '54']],
  ['abcdefg', ['ab', 'ac', 'bd', 'be', 'df', 'eg', 'fg', 'af']],
];
for (const [labels, pairs] of topologies) {
  const graph = { nodes: [...labels], edges: pairs.map(pair => [...pair]) };
  for (const settings of [card, workflow, odd]) compare('rounded ' + labels, { ...settings, ...graph });
  compare('Canvas TB ' + labels, { ...canvas, ...graph, exact: true }, true);
  compare('quarter pixel ' + labels, { ...odd, ...graph, exact: true });
}
compare('Unicode and numeric IDs', {
  ...card, nodes: ['2', '10', '01', '编辑', '🔵', 'a.b', '1'],
  edges: [['编辑', '🔵'], ['10', 'a.b'], ['01', '1'], ['2', '1']],
});

// Deterministic permutations vary insertion order independently of topology.
let state = 0x29d80cc1;
function random(limit) {
  state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
  return Math.floor(state / 4294967296 * limit);
}
function shuffle(array) {
  for (let i = array.length; i > 1; --i) {
    const j = random(i);
    [array[i - 1], array[j]] = [array[j], array[i - 1]];
  }
  return array;
}
for (let trial = 0; trial < 128; ++trial) {
  const nodes = Array.from({ length: random(13) + 2 }, (_, i) => (trial % 3 ? 'v' : '') + i);
  const edges = [];
  const density = random(65);
  for (let i = 0; i < nodes.length; ++i) {
    for (let j = i + 1; j < nodes.length; ++j) {
      if (random(100) < density) edges.push([nodes[i], nodes[j]]);
    }
  }
  const settings = [odd, card, canvas, workflow][trial % 4];
  compare('generated ' + trial, {
    ...settings, nodes: shuffle(nodes), edges: shuffle(edges), exact: trial % 2 === 0,
  }, settings === canvas);
}
assert.ok(fractions > 0);

const split = { ...odd, nodes: ['a', 'b', 'c'], edges: [['a', 'b'], ['a', 'c']] };
const referenceSplit = reference(split);
assert.equal(referenceSplit[0].y, 50);
assert.equal(reference({ ...split, exact: true })[0].y, 49.5);
assert.notDeepEqual(execute({ ...split, exact: true }).positions, referenceSplit);
assert.notDeepEqual(execute({ ...split, ranksep: split.ranksep + 1 }).positions, referenceSplit);
assert.notDeepEqual(execute({ ...split, edges: [['a', 'b'], ['b', 'c']] }).positions, referenceSplit);
// The same 48 cards can require 129, 130 or 131 exchanges, depending
// on the final edge. Preserve insertion order when changing the fixture.
const pivot = JSON.parse(readFileSync(new URL('../src/pivot-limit.json', import.meta.url)));
const limit = { ...card, ...pivot };
const below = { ...limit, edges: [...limit.edges, ['2', '6']] };
const above = { ...limit, edges: [...limit.edges, ['0', '18']] };
compare('one pivot below the limit', below);
compare('last allowed pivot', limit);
assert.deepEqual(execute({ ...limit, exact: true }).positions, reference({ ...limit, exact: true }));
assert.equal(reference(above).length, 48);
assert.deepEqual(execute(above), { error: 'UnsupportedShape' });

// Boundary checks are independent of Dagre's recursion limits.
const chain = Array.from({ length: 512 }, (_, i) => String(i));
const chainEdges = chain.slice(1).map((id, i) => [chain[i], id]);
const long = execute({ ...card, nodes: chain, edges: chainEdges });
assert.equal(long.positions.length, 512);
assert.deepEqual(long.positions.at(-1), { x: 24 + 511 * 360, y: 24 });
assert.deepEqual(execute({ ...card, nodes: [], edges: [] }), { positions: [] });
for (const req of [
  { ...card, nodes: chain, edges: [...chainEdges, ...chain.slice(2).map(id => ['0', id])] },
  { ...split, edges: [['a', 'a']] },
  { ...split, edges: [['a', 'b'], ['b', 'a']] },
  { ...split, nodes: ['__proto__'], edges: [] },
  { ...split, nodes: Array.from({ length: 513 }, (_, i) => String(i)), edges: [] },
]) assert.deepEqual(execute(req), { error: 'UnsupportedShape' });
for (const req of [
  '{', { ...split, nodes: ['a', 'a'] }, { ...split, edges: [['a', 'missing']] },
  { ...split, width: '121' }, { ...split, height: 0 }, { ...split, rankdir: 'TB' },
  { ...split, nodes: [123] }, { ...split, edges: [['a']] }, { ...split, exact: 1 },
]) execute(req, 2);
// A lost fixture or skipped graph must also fail the comparison.
assert.deepEqual({ comparisons, points, fractions }, { comparisons: 194, points: 1509, fractions: 200 });
console.log(comparisons + ' Dagre comparisons, ' + points + ' positions, ' + fractions + ' fractional, negative controls passed');
