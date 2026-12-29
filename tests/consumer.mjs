import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const readme = readFileSync(join(root, 'README.md'), 'utf8');
const examples = [...readme.matchAll(/```zig\n([\s\S]*?)\n```/g)].map(m => m[1]);
assert.equal(examples.length, 3);
const temp = mkdtempSync(join(tmpdir(), 'dagre-layout-'));
const cwd = join(temp, 'consumer');

function insert(name, anchor, addition) {
  const path = join(cwd, name);
  const original = readFileSync(path, 'utf8');
  assert.match(original, anchor);
  writeFileSync(path, original.replace(anchor, '$&\n' + addition + '\n'));
}

try {
  mkdirSync(cwd);
  symlinkSync(root, join(temp, 'dagre-layout-zig'), 'dir');
  execFileSync('zig', ['init'], { cwd, stdio: 'pipe' });
  insert('build.zig.zon', /\.dependencies\s*=\s*\.\{/, examples[0]);
  insert('build.zig', /^([ \t]*)const exe = b\.addExecutable\(\.\{[\s\S]*?^\1\}\);/m, examples[1]);
  writeFileSync(join(cwd, 'src/main.zig'), examples[2] + '\n');
  const run = spawnSync('zig', ['build', 'run'], { cwd, encoding: 'utf8' });
  if (run.error) throw run.error;
  assert.equal(run.status, 0, run.stderr);
  assert.equal(run.stdout, '');
  assert.equal(run.stderr, 'b at 384,24\n');
  console.log('README consumer verified');
} finally {
  rmSync(temp, { recursive: true, force: true });
}
