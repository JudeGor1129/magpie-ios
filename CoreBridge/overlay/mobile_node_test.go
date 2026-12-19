package plugin

import (
	"context"
	"encoding/json"
	"slices"
	"testing"
	"time"
)

func TestIOSNPMNodeBuiltins(t *testing.T) {
	plugin, middleware := IOSPluginModules(false), IOSPluginModules(true)
	for _, modules := range [][]string{plugin, middleware} {
		seen := make(map[string]bool)
		for _, name := range modules {
			if seen[name] {
				t.Fatalf("duplicate builtin: %s", name)
			}
			seen[name] = true
		}
	}
	for _, id := range []string{"module", "net", "util", "util/types", "events", "querystring", "assert/strict"} {
		for _, name := range []string{id, "node:" + id} {
			if !slices.Contains(plugin, name) || slices.Contains(middleware, name) || !iosWorkerBuiltin(name) {
				t.Fatalf("wrong bundle scope for %s", name)
			}
		}
	}
	for _, name := range []string{"node:child_process", "child_process", "node:node:net", "module/extra", "node:tls", "node:bun", "node:events/", "assert/strict/extra", "node:node:querystring"} {
		if iosWorkerBuiltin(name) {
			t.Fatalf("unexpected worker builtin: %s", name)
		}
	}
	source := `import {createRequire, isBuiltin} from 'node:module'
import net from 'node:net'
import {promisify} from 'node:util'
const local = createRequire(import.meta.url)
if (!isBuiltin('net') || local('net') !== net || local('module').createRequire !== createRequire || local('util').promisify !== promisify) throw Error('aliases')
export default async function Plugin() {
  const family = await promisify((ip, done) => done(null, net.isIP(ip)))('::ffff:192.0.2.1')
  return {auth:{provider:'node-'+family, methods:[]}}
}`
	files := map[string][]byte{
		"package.json": []byte(`{"name":"node-demo","version":"1.0.0","main":"./src/main.mjs"}`),
		"src/main.mjs": []byte(source),
	}
	iosDiscoveryBundle(t, files, "node-demo", "1.0.0", "node-6")
}

func TestIOSNPMNodePackageEvents(t *testing.T) {
	files := map[string][]byte{
		"package.json": []byte(`{"name":"events-demo","version":"1.0.0","main":"./src/main.mjs"}`),
		"src/main.mjs": []byte(`import EventEmitter, {once} from 'node:events'
import assert from 'node:assert/strict'
import {isMap} from 'node:util/types'
import {send} from 'event-source-fixture'
export default async function Plugin() {
  const bus = new EventEmitter()
  const ready = once(bus, 'ready')
  send(bus, 'tag=node&tag=events')
  const [provider, info] = await ready
  assert(isMap(info))
  assert.deepEqual(info.get('tag'), ['node', 'events'])
  assert.equal(bus.listenerCount('error'), 0)
  return {auth:{provider,methods:[]}}
}`),
		"node_modules/event-source-fixture/package.json": []byte(`{"main":"index.cjs"}`),
		"node_modules/event-source-fixture/index.cjs": []byte(`const events = require('events')
const {decode} = require('querystring')
exports.send = (bus, data) => {
  if (!(bus instanceof events.EventEmitter)) throw Error('emitter identity')
  const query = decode(data)
  bus.emit('ready', query.tag.join('-'), new Map(Object.entries(query)))
}`),
	}
	iosDiscoveryBundle(t, files, "events-demo", "1.0.0", "node-events")
}

func TestIOSNPMNodeRuntime(t *testing.T) {
	ids, err := json.Marshal(iosWorkerNodeModules[:])
	if err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string]string{
		"module": `const mod = require('module')
const expected = ` + string(ids) + `.concat('child_process')
if (expected.length !== mod.builtinModules.length || !expected.every(key => mod.builtinModules.includes(key))) return false
const local = mod.createRequire(new URL('file:///package/src/index.js'))
if (mod !== local('node:module') || mod.Module !== mod || module.require('util') !== local('node:util')) return false
for (const id of mod.builtinModules) {
  if (!mod.isBuiltin(id) || !mod.isBuiltin('node:'+id) || local(id) !== require('node:'+id) || local.resolve('node:'+id) !== 'node:'+id) return false
}
for (const id of ['node:node:net', 'node:node:events', 'events/extra', 'node:assert/strict/more', 'net/sub', 'node:tls', 'node:bun', 'constructor', '__proto__', './x.js', '../x.json', '/package/x.js', 'file:///package/x.js', 'unknown', null]) {
  if (mod.isBuiltin(id)) return false
  try { local(id); return false } catch {}
  try { local.resolve(id); return false } catch {}
}
for (const base of ['../main.js', 'https://invalid.test/main.js', 'file://server/package/main.js', 'file:///package/%2e%2e/main.js', '/package/../tmp/x', '/outside.js', null]) {
  try { mod.createRequire(base); return false } catch {}
}
return !mod._load && !mod._resolveFilename`,
		"events": `const Events = require('events')
if (Events !== Events.EventEmitter || require('node:util/types') !== require('util').types) return false
function Bus() { Events.call(this) }
require('util').inherits(Bus, Events)
const bus = new Bus(), key = Symbol('tick'), log = []
function tail(n) { log.push('tail:'+n) }
function first(n) {
  if (this !== bus) throw Error('receiver')
  log.push('first:'+n)
  bus.off(key, tail).emit(key, n + 1)
}
bus.addListener(key, tail).on(key, tail).prependOnceListener(key, first)
if (bus.eventNames()[0] !== key || bus.listeners(key)[0] !== first || bus.rawListeners(key)[0].listener !== first) return false
if (!bus.emit(key, 1) || log.join() !== 'first:1,tail:2,tail:1,tail:1' || Events.listenerCount(bus, key) !== 1) return false
bus.removeAllListeners(key)
let reentered = false, calls = 0
bus.once('nested', () => { reentered = true; bus.emit('nested') }).once('nested', () => calls++)
bus.emit('nested')
if (!reentered || calls !== 1 || bus.emit('nested') || bus.eventNames().length) return false
const failure = new Error('test')
try { bus.emit('error', failure); return false } catch (error) { if (error !== failure) return false }
try { bus.on('x', null); return false } catch (error) { if (!(error instanceof TypeError)) return false }
const pending = Events.once(bus, 'result')
bus.emit('error', failure)
try { await pending; return false } catch (error) { if (error !== failure || bus.eventNames().length) return false }
const server = require('node:http').createServer(() => {})
if (!(server instanceof Events) || server.listening || server.address() !== null) return false
try { await Events.once(bus, 'unused', {signal:{}}); return false } catch (error) { if (!(error instanceof TypeError) || bus.eventNames().length) return false }
const controller = new AbortController()
const notification = Events.once(controller.signal, 'abort')
const aborted = Events.once(bus, 'result', {signal:controller.signal})
controller.abort()
try { await aborted; return false } catch (error) { if (error.name !== 'AbortError' || bus.eventNames().length) return false }
return (await notification)[0].type === 'abort'`,
		"querystring": `const qs = require('node:querystring')
if (qs.parse !== qs.decode || qs.stringify !== qs.encode) return false
const q = qs.parse('a=a+b&a=%2B&__proto__=safe&constructor=%E4%B8%AD&=empty&flag&bad=%E0%A4%ZZ%2F')
if (Object.getPrototypeOf(q) !== null || q.a.join('|') !== 'a b|+' || q.__proto__ !== 'safe' || q.constructor !== '中' || q[''] !== 'empty' || q.flag !== '' || q.bad !== '�%ZZ/') return false
const data = 'a=x&'.repeat(1002) + 'end=true'
if (qs.parse(data).a.length !== 1000 || qs.parse(data, '&', '=', {maxKeys:0}).end !== 'true') return false
if (qs.parse('k:=a:=b;;k:=c', ';;', ':=', {maxKeys:1}).k !== 'a:=b') return false
if (qs.escape('a +') !== 'a%20%2B' || qs.unescape('%FF%41') !== '�A') return false
if (qs.parse('k=abc', '&', '=', {decodeURIComponent:s=>s.toUpperCase()}).K !== 'ABC') return false
return qs.stringify({tag:['x y','+','中'],skip:[],n:Infinity,ok:true,empty:null}) === 'tag=x%20y&tag=%2B&tag=%E4%B8%AD&n=&ok=true&empty='`,
		"strict": `const assert = require('node:assert/strict')
if (assert !== assert.strict || assert.equal !== assert.strictEqual || assert.deepEqual !== assert.deepStrictEqual) return false
const a = {buf:Buffer.from('ok')}, b = {buf:Buffer.from('ok')}
a.self = a; b.self = b
assert.deepEqual(a, b)
const equals = require('util').isDeepStrictEqual
if (!equals(new Set([2,1]), new Set([1,2])) || equals(new Map([['k',1]]), new Map([['k',2]]))) return false
const key = Symbol('key')
if (equals({[key]:1}, {[key]:2}) || equals(Buffer.from('ab'), Buffer.from('ac'))) return false
assert.equal(NaN, NaN)
assert.throws(() => assert.equal(1, 2), {code:'ERR_ASSERTION', actual:1, expected:2})
assert.throws(() => { throw new TypeError('invalid') }, TypeError)
await assert.rejects(Promise.reject(new Error('invalid')), /invalid/)
for (const check of [() => assert(false), () => assert.equal(0, -0), () => assert.equal('1', 1), () => assert.deepEqual([,], [undefined]), () => assert.deepEqual({}, Object.create(null)), () => assert.deepEqual(a, {buf:Buffer.from('no')}), () => assert.throws(() => {})]) {
  try { check(); return false } catch (error) { if (!(error instanceof assert.AssertionError) || error.code !== 'ERR_ASSERTION') return false }
}
return true`,
		"net": `const net = require('node:net')
for (const ip of ['0.0.0.0', '127.0.0.1', '255.255.255.255']) {
  if (net.isIP(ip) !== 4 || !net.isIPv4(ip) || net.isIPv6(ip)) return false
}
for (const ip of ['::', '::1', '2001:db8:1:2:3:4:5:6', 'fe80::a%en0', '::ffff:192.0.2.2']) {
  if (net.isIP(ip) !== 6 || !net.isIPv6(ip) || net.isIPv4(ip)) return false
}
for (const ip of [null, '', 'localhost', '1.2.3', '01.0.0.1', '256.0.0.1', '1.1.1.1:80', '[::1]', '::1%', '1::2::3', '1:2:3:4:5:6:7:8::', '::ffff:01.0.0.1']) {
  if (net.isIP(ip) !== 0 || net.isIPv4(ip) || net.isIPv6(ip)) return false
}
for (const call of [() => net.connect(), () => net.createConnection(), () => net.createServer(), () => new net.Socket(), () => new net.Server()]) {
  try { call(); return false } catch (e) { if (e.code !== 'ENOTSUP') return false }
}
return true`,
		"util": `const {promisify, types, format, inspect, inherits} = require('util')
const sum = promisify(function(value, done) { done(null, this.n + value); done(null, 0) })
if (await sum.call({n:2}, 3) !== 5) return false
const failure = new Error('fixture')
for (const fn of [done => done(failure), () => {throw failure}]) {
  try { await promisify(fn)(); return false } catch (e) { if (e !== failure) return false }
}
const special = () => {}
special[promisify.custom] = async () => 7
if (promisify(special) !== special[promisify.custom] || await promisify(special)() !== 7) return false
function Parent() {}
function Child() {}
inherits(Child, Parent)
if (!(new Child() instanceof Parent) || Child.super_ !== Parent) return false
const bytes = Buffer.from('abc')
return types.isUint8Array(bytes) && types.isTypedArray(bytes) && !types.isTypedArray(new DataView(bytes.buffer)) && types.isNativeError(failure) && format('%s:%d', 'ok', bytes.length) === 'ok:3' && inspect.custom === Symbol.for('nodejs.util.inspect.custom')`,
	} {
		t.Run(name, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			vm, err := mobileLoad(ctx, "module.exports.onRequest = async () => {\n"+body+"\n}", "")
			if err != nil {
				t.Fatal(err)
			}
			var result struct{ Body bool }
			if err := vm.call(ctx, "onRequest", map[string]any{}, &result); err != nil || !result.Body {
				t.Fatalf("node:%s runtime: %+v, %v", name, result, err)
			}
		})
	}
}

func TestIOSNPMNodeWorker(t *testing.T) {
	root, vm := iosWorkerFixture(t, `return {output:'fixture'}`)
	iosWorkerFile(t, root, "job.ts", `import {createRequire, isBuiltin} from 'node:module'
import {isIP} from 'net'
import util from 'node:util'
const local = createRequire(__filename)
if (isBuiltin('node:child_process') || local('node:net').isIP !== isIP) throw Error('worker scope')
process.stdout.write(util.format('%s:%d', local.resolve('util'), isIP('127.0.0.1')))`)
	raw, err := vm.startWorker("run", `["job.ts"]`)
	var result iosWorkerResult
	if err != nil || json.Unmarshal([]byte(raw), &result) != nil || result != (iosWorkerResult{Stdout: "util:4"}) {
		t.Fatalf("unexpected node worker result: %q, %v", result.Stdout, err)
	}
	iosWorkerFile(t, root, "nested.js", `require('module').createRequire(__filename)('child_process')`)
	if _, err := vm.startWorker("run", `["nested.js"]`); err == nil {
		t.Fatal("worker loaded child_process through createRequire")
	}
}

func TestIOSNPMNodeWorkerEvents(t *testing.T) {
	root, _ := iosWorkerFixture(t, `const Events = require('node:events')
const child = spawn('node', ['job.ts', 'v=a+b&v=%2B'])
if (!(child instanceof Events) || !(child.stdout instanceof Events)) throw Error('worker emitter')
let text = ''
child.stdout.setEncoding('utf8').on('data', chunk => { text += chunk })
const [code] = await Events.once(child, 'close')
return {output:code + ':' + text}`)
	iosWorkerFile(t, root, "job.ts", `import {EventEmitter} from 'events'
import {parse, stringify} from 'node:querystring'
import {strictEqual} from 'assert/strict'
import {isBuiltin} from 'module'
const bus = new EventEmitter()
strictEqual(isBuiltin('node:child_process'), false)
bus.once('write', (value: string) => process.stdout.write(value))
bus.emit('write', stringify(parse(process.argv[2])))
bus.emit('write', 'unexpected')`)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	answer, err := mobileRunTool(ctx, root, "run", json.RawMessage(`{}`), "test")
	if err != nil || answer.Text != "0:v=a%20b&v=%2B" {
		t.Fatalf("worker event output: %q, %v", answer.Text, err)
	}
}
