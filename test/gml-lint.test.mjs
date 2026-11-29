// The GML must stay GML: the Node runtime would accept JavaScript-only
// syntax and methods that GameMaker refuses, so this fails on any of them,
// and on any call to a function that is neither defined in the SDK nor one
// of the GameMaker built-ins the runtime stands in for.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { SCRIPTS, createWorld } from './gml-runtime.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const sources = SCRIPTS.map(name => ({ name, text: fs.readFileSync(path.join(root, 'scripts', name, `${name}.gml`), 'utf8') }));
const events = fs.readdirSync(path.join(root, 'objects/obj_ravensight')).filter(f => f.endsWith('.gml'))
  .map(f => ({ name: f, text: fs.readFileSync(path.join(root, 'objects/obj_ravensight', f), 'utf8') }))
  .concat([{ name: 'ExampleUsage.gml', text: fs.readFileSync(path.join(root, 'example/ExampleUsage.gml'), 'utf8') }]);
const strip = text => text.replace(/\/\/.*$/gm, '').replace(/\/\*[\s\S]*?\*\//g, '').replace(/"(?:[^"\\\n]|\\.)*"/g, '""');

const FORBIDDEN = [
  [/===|!==/, 'strict equality'], [/=>/, 'arrow function'], [/\b(let|const|class|new|this|null|of|typeof|instanceof|await|async|yield)\b/, 'JavaScript keyword'],
  [/`/, 'template literal'], [/\?\.|\?\?/, 'optional chaining or nullish operator'], [/\.(length|push|pop|map|filter|slice|splice|indexOf|includes|join|split|forEach|toString|keys)\b/, 'JavaScript method'],
  [/'/, 'single-quoted string'],
];

for (const file of [...sources, ...events]) {
  test(`${file.name} uses GML only`, () => {
    const code = strip(file.text);
    code.split('\n').forEach((line, i) => {
      for (const [pattern, what] of FORBIDDEN) assert.ok(!pattern.test(line), `${file.name}:${i + 1}: ${what}: ${line.trim()}`);
    });
  });
}

test('every function called is defined in the SDK or is a GameMaker built-in', () => {
  const world = createWorld();
  const defined = new Set();
  for (const { text } of sources) for (const m of text.matchAll(/function\s+(\w+)\s*\(/g)) defined.add(m[1]);
  const builtins = new Set(Object.keys(world.gml));
  const callable = name => defined.has(name) || builtins.has(name);
  const keywords = new Set(['if', 'for', 'while', 'switch', 'return', 'function', 'catch', 'with', 'repeat']);
  for (const { name, text } of [...sources, ...events]) {
    for (const m of strip(text).matchAll(/(?<![.\w])([a-z_][a-z0-9_]*)\s*\(/gi)) {
      const fn = m[1];
      if (keywords.has(fn) || /^_[^_]/.test(fn)) continue;
      assert.ok(callable(fn), `${name}: ${fn}() is not defined`);
    }
  }
});

// GameMaker has one global namespace for script functions: a second
// definition replaces the first. The scrub's byte test __rs_is_hex was
// shadowed by the core's string test of the same name, so no IPv6 address
// was ever scrubbed on the device (fixed in 0.2.1).
test('no function is defined twice across the scripts', () => {
  const seen = new Map();
  for (const { name, text } of sources) {
    for (const m of strip(text).matchAll(/function\s+(\w+)\s*\(/g)) {
      assert.ok(!seen.has(m[1]), `${m[1]} is defined in ${seen.get(m[1])} and ${name}`);
      seen.set(m[1], name);
    }
  }
});
