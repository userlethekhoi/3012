const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const sources = {
  'math.js': { source: 'exports.sum = (a,b) => a+b;' },
  'config.json': { source: '{"name":"Tiếng Việt 🙂"}', json: true },
  'cycle-a.js': { source: 'exports.a = 1; exports.b = require("./cycle-b").b;' },
  'cycle-b.js': { source: 'exports.b = require("./cycle-a").a + 1;' },
  'bad.js': { source: 'throw new Error("broken module")' },
  'zero.js': { source: 'module.exports = 0;' },
};
let loads = 0;
const context = vm.createContext({
  __3012ResolveModule(name, parent) {
    loads++;
    let id = path.posix.normalize(path.posix.join(path.posix.dirname(parent), name));
    if (!sources[id]) id += '.js';
    return JSON.stringify(sources[id] ? {path:id, ...sources[id]} : {error:'Node runtime required: ' + name});
  }
});
vm.runInContext(fs.readFileSync(path.join(__dirname, '../Sources/Resources/JavaScript/commonjs_loader.js'), 'utf8'), context);
context.__3012RunCommonJS(`
  const math = require('./math');
  if (math.sum(20,22) !== 42) throw Error('module exports');
  if (require('./config.json').name !== 'Tiếng Việt 🙂') throw Error('JSON');
  if (require('./cycle-a').b !== 2) throw Error('cycle');
  if (require('./zero') !== 0 || require('./zero') !== 0) throw Error('primitive exports/cache');
  if (__filename !== 'main.cjs' || __dirname !== '.') throw Error('entry location');
`, 'main.cjs');
assert.throws(() => context.require('fs'), /Node runtime required/);
assert.throws(() => context.require('./bad'), /broken module/);
sources['bad.js'].source = 'module.exports = 7;';
assert.equal(context.require('./bad'), 7, 'failed module must not poison the cache');
assert.ok(loads > 5);
console.log('CommonJS execution passed: JS, JSON, cycles, cache, entry context, errors and retry.');
