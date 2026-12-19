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
	for _, id := range []string{"module", "net", "util", "util/types", "events", "querystring", "assert", "assert/strict", "process", "timers", "timers/promises", "string_decoder"} {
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
		"streaming": `const {StringDecoder} = require('node:string_decoder')
const timer = require('timers/promises')
const proc = require('node:process')
if (proc.platform !== 'ios' || proc !== require('process') || Object.keys(proc.env).length) return false
const decoder = new StringDecoder('utf8')
const chunks = [Buffer.from([0x61,0xe6]),Buffer.from([0xb1,0x89,0xf0]),Buffer.from([0x9f,0x90,0x9f])]
if (decoder.write(chunks[0]) !== 'a' || decoder.write(chunks[1]) !== '汉' || decoder.end(chunks[2]) !== '🐟') return false
if (decoder.end(Buffer.from([0xe6])) !== '�' || decoder.end() !== '') return false
if (Buffer.concat(chunks,2).toString('hex') !== '61e6' || Buffer.concat(chunks,9)[8] !== 0) return false
if (await timer.setTimeout(1,42) !== 42 || await timer.setImmediate('ok') !== 'ok') return false
const c = new AbortController()
const promise = timer.setTimeout(2000,1,{signal:c.signal})
c.abort()
try { await promise; return false } catch (e) { return e.name === 'AbortError' && e.code === 'ABORT_ERR' }`,
		"buffer": `const assert = require('node:assert/strict')
const {SlowBuffer, constants} = require('node:buffer')
assert.strictEqual(Buffer, globalThis.Buffer)
assert.strictEqual(Buffer, require('buffer').Buffer)
assert(Buffer.isBuffer(SlowBuffer(2)))
assert.throws(() => Buffer.alloc(constants.MAX_LENGTH + 1), RangeError)
assert.throws(() => Buffer.allocUnsafe(-1), RangeError)
assert.throws(() => Buffer.concat([{}], 0), TypeError)
assert.strictEqual(Buffer.from('deadaZ', 'hex').toString('hex'), 'dead')
assert.strictEqual(Buffer.alloc(5, 'abcd', 'hex').toString('hex'), 'abcdabcdab')
assert.strictEqual(Buffer.from('é', 'binary').toString('latin1'), 'é')
assert.strictEqual(Buffer.from([255]).toString('ascii'), '\x7f')
assert.strictEqual(Buffer.from('🐟汉', 'ucs-2').toString('utf16le'), '🐟汉')
assert.strictEqual(Buffer.byteLength('汉🐟'), 7)
assert.strictEqual(Buffer.alloc(2).write('汉'), 0)
const bytes = Buffer.alloc(36, 9), b = bytes.slice(2,-2)
assert(Buffer.isBuffer(b) && Buffer.isBuffer(b.subarray(1)))
b.writeInt16LE(-2, 0)
b.writeUint32BE(0xfedcba98, 2)
b.writeFloatLE(0.5, 6)
b.writeDoubleBE(-2.5, 10)
b.writeBigUInt64LE(0x123456789abcdef0n, 18)
assert.strictEqual(bytes[2], 254)
assert.strictEqual(b.readInt16LE(), -2)
assert.strictEqual(b.readUInt32BE(2), 0xfedcba98)
assert.strictEqual(b.readFloatLE(6), 0.5)
assert.strictEqual(b.readDoubleBE(10), -2.5)
assert.strictEqual(b.readBigUInt64LE(18), 0x123456789abcdef0n)
assert.throws(() => b.readUInt8(32), RangeError)
assert.throws(() => b.readUInt16BE(1.5), RangeError)
assert.throws(() => b.writeUInt8(-1), RangeError)
assert.throws(() => b.writeInt16LE(32768), RangeError)
assert.throws(() => b.writeBigUInt64LE(1n << 64n), RangeError)
assert.throws(() => b.writeInt32LE(1, 29), RangeError)
const long = '汉'.repeat(1023) + '🐟z'
assert.strictEqual(Buffer.from(long, 'utf16le').toString('ucs2'), long)
assert.strictEqual(bytes[34], 9)
assert.strictEqual(Buffer.from(new DataView(bytes.buffer, 2, 2)).toString('hex'), 'feff')
assert.strictEqual(Buffer.from(bytes.buffer, 2, 2).toString('hex'), 'feff')
assert(Buffer.from(JSON.parse(JSON.stringify(b))).equals(b))
const copy = Buffer.from('abcd')
copy.copy(copy, 1, 0, 3)
assert(copy.includes('abc') && copy.indexOf('bc') === 2 && Buffer.compare(copy, Buffer.from('aabc')) === 0)
return true`,
		"text": `const {StringDecoder} = require('string_decoder')
const utf = new StringDecoder('utf16le'), b64 = new StringDecoder('base64url')
const bytes = Buffer.from('汉🐟', 'ucs2')
if (utf.write(bytes.slice(0,1)) || utf.write(bytes.slice(1,4)) !== '汉' || utf.end(bytes.slice(4)) !== '🐟') return false
if (b64.write(Buffer.from([255])) || b64.end(Buffer.from([239])) !== '_-8') return false
const dest = new Uint8Array(4), {read, written} = new TextEncoder().encodeInto('汉🐟', dest)
if (read !== 1 || written !== 3) return false
try { new TextDecoder('utf-8', {fatal:true}).decode(Buffer.from([255])); return false } catch {}
return Buffer.from([239,187,191,111,107]).toString() === '\ufeffok' && Buffer.from([255,65]).toString() === '�A'`,
		"assert-os-path": `const assert = require('assert'), os = require('node:os'), path = require('path/posix')
assert.equal(1, '1')
assert.notEqual(null, 0)
assert.strictEqual(assert.strict, require('node:assert/strict'))
assert.throws(() => assert.strictEqual(1,'1'), assert.AssertionError)
assert.doesNotThrow(() => assert.ifError(null))
await assert.doesNotReject(async () => 1)
assert.strictEqual(os.hostname(), 'localhost')
assert.strictEqual(os.userInfo().homedir, '/data')
assert.deepStrictEqual(os.networkInterfaces(), {})
assert.strictEqual(os.endianness(), 'LE')
assert.strictEqual(path.relative('/data/a/b','/data/main.js'), '../../main.js')
return path.format(path.parse('/package/dir/x.tar.gz')) === '/package/dir/x.tar.gz'`,
		"callback-timers": `const timers = require('node:timers'), p = require('timers/promises')
if (timers.promises !== p || timers.setTimeout !== globalThis.setTimeout) return false
let cancelled = true
const fail = () => { cancelled = false }
timers.clearTimeout(timers.setTimeout(fail, 1))
timers.clearInterval(timers.setInterval(fail, 1))
timers.clearImmediate(timers.setImmediate(fail))
const tick = await new Promise(resolve => {
  let n = 0
  const handle = timers.setInterval(function(delta) {
    n += delta
    if (n >= 4) { timers.clearInterval(handle); resolve(this === handle && n === 4) }
  }, 1, 2)
})
if (!tick || await new Promise(r => timers.setImmediate(r, 7)) !== 7) return false
if (await new Promise(r => timers.setTimeout(r, 1, 'ok')) !== 'ok') return false
await p.scheduler.wait(1)
await p.scheduler.yield()
const reason = new Error('cancelled')
try { await p.setImmediate(0, {signal:AbortSignal.abort(reason)}); return false } catch (e) { if (e.cause !== reason) return false }
return cancelled`,
		"webcrypto-keys": `const assert = require('assert/strict'), c = require('node:crypto'), subtle = c.subtle
const raw = Buffer.from([255,1,2,3,255]), input = raw.subarray(1,4)
const alg = {name:'HMAC', hash:{name:'SHA-256'}}, msg = Buffer.from('payload')
const signer = await subtle.importKey('raw', input, alg, false, ['sign'])
const verifier = await subtle.importKey('raw', input, alg, true, ['verify'])
input.fill(0)
alg.hash.name = 'SHA-1'
assert(!('__raw' in signer) && Object.isFrozen(signer.usages) && Object.isFrozen(signer.algorithm.hash))
assert.strictEqual(signer.algorithm.hash.name, 'SHA-256')
await assert.rejects(subtle.exportKey('raw', signer))
await assert.rejects(subtle.exportKey('raw', {...signer, extractable:true}))
await assert.rejects(subtle.sign('HMAC', {...signer}, msg))
await assert.rejects(subtle.sign('HMAC', verifier, msg))
await assert.rejects(subtle.importKey('raw', input, alg, true, ['encrypt']))
const first = await subtle.exportKey('raw', verifier)
new Uint8Array(first).fill(0)
assert.strictEqual(Buffer.from(await subtle.exportKey('raw', verifier)).toString('hex'), '010203')
const signature = await subtle.sign('HMAC', signer, msg)
assert(c.createHmac('sha256', Buffer.from([1,2,3])).update(msg).digest().equals(new Uint8Array(signature)))
assert(await subtle.verify('HMAC', verifier, signature, msg))
await assert.rejects(subtle.verify('HMAC', signer, signature, msg))
new Uint8Array(signature)[0] ^= 1
assert(!await subtle.verify('HMAC', verifier, signature, msg))
return c.webcrypto.subtle === subtle && globalThis.crypto.subtle === subtle`,
		"webcrypto-cipher": `const assert = require('assert/strict'), c = require('crypto'), s = c.webcrypto.subtle
const data = Buffer.from('汉字'), iv = Buffer.alloc(12), raw = Buffer.alloc(16)
const key = await s.importKey('raw', raw, 'AES-GCM', false, ['encrypt','decrypt'])
const opts = {name:'AES-GCM', iv, additionalData:Buffer.from('aad'), tagLength:96}
const encrypted = await s.encrypt(opts, key, data)
assert.strictEqual(encrypted.byteLength, data.length + 12)
assert(Buffer.from(await s.decrypt(opts, key, encrypted)).equals(data))
const dec = c.createDecipheriv('aes-128-gcm', raw, iv, {authTagLength:12})
dec.setAAD(opts.additionalData).setAuthTag(Buffer.from(encrypted).subarray(-12))
assert(Buffer.concat([dec.update(Buffer.from(encrypted).subarray(0,-12)), dec.final()]).equals(data))
new Uint8Array(encrypted)[0] ^= 1
await assert.rejects(s.decrypt(opts, key, encrypted))
await assert.rejects(s.encrypt({...opts, tagLength:88}, key, data))
await assert.rejects(s.encrypt({...opts, iv:Buffer.alloc(16)}, key, data))
await assert.rejects(s.encrypt({name:'AES-CBC', iv:Buffer.alloc(16)}, key, data))
const cbc = await s.importKey('raw', raw, 'AES-CBC', false, ['encrypt','decrypt'])
const params = {name:'AES-CBC', iv:Buffer.alloc(16)}
return Buffer.from(await s.decrypt(params, cbc, await s.encrypt(params, cbc, data))).equals(data)`,
		"crypto-kdf-random": `const c = require('crypto'), assert = require('assert/strict')
const msg = Buffer.from('abc'), hash = c.createHash('md5').update(msg)
msg.fill(0)
assert.strictEqual(hash.digest('hex'), '900150983cd24fb0d6963f7d28e17f72')
assert.throws(() => hash.digest())
assert.strictEqual(Buffer.from(await c.subtle.digest('SHA-384', msg)).length, 48)
const pass = Buffer.from('password'), salt = Buffer.from('salt')
const k = await c.subtle.importKey('raw', pass, 'PBKDF2', false, ['deriveBits'])
const opts = {name:'PBKDF2', salt, iterations:1, hash:'SHA-1'}
const out = Buffer.from(await c.subtle.deriveBits(opts,k,160))
assert.strictEqual(out.toString('hex'), '0c60c80f961f0e71f3a9b524af6012062fe037a6')
assert(c.timingSafeEqual(out, c.pbkdf2Sync(pass,salt,1,20,'sha1')))
await assert.rejects(c.subtle.deriveBits(opts,k,7))
assert.throws(() => c.scryptSync(pass,salt,16,{N:16,r:1,p:1,maxmem:1}))
const call = (fn,...args) => new Promise((resolve,reject) => fn(...args,(e,b) => e ? reject(e) : resolve(b)))
assert.strictEqual((await call(c.scrypt,pass,salt,16,{N:16,r:1,p:1})).length,16)
assert.strictEqual((await call(c.randomBytes,4097)).length,4097)
const buf = Buffer.alloc(4100, 1), view = buf.subarray(1,-1)
assert.strictEqual(c.getRandomValues(view), view)
assert(buf[0] === 1 && buf[4099] === 1)
assert.throws(() => c.getRandomValues(new Uint8Array(65537)))
assert.throws(() => c.randomInt(2 ** 48))
return (await call(c.randomInt, -1, 0)) === -1`,
		"bun-binary": `const fs = require('fs'), assert = require('assert/strict')
const bytes = Buffer.from([1,255,0,2]), path = '/data/nested/file'
await fs.promises.mkdir('/data/nested', {recursive:true})
assert.strictEqual(await Bun.write(path, bytes.subarray(1,-1)), 2)
const file = Bun.file(path)
assert.strictEqual(Buffer.from(await file.arrayBuffer()).toString('hex'), 'ff00')
assert.strictEqual(Buffer.from(await file.bytes()).toString('hex'), 'ff00')
assert.strictEqual(await Bun.write(path, '汉'), 3)
assert.strictEqual(await file.text(), '汉')
const p = require('node:fs/promises')
assert.strictEqual(p, fs.promises)
await p.access(path, fs.constants.W_OK)
await p.appendFile(path, '00ff', 'hex')
assert.strictEqual((await p.stat(path)).size, 5)
assert.strictEqual(await p.realpath(path), path)
const list = await p.readdir('/data/nested', {withFileTypes:true})
assert(list.length === 1 && list[0].name === 'file' && list[0].isFile())
await p.copyFile(path, path + '.copy')
await p.rename(path + '.copy', path + '.bak')
assert.strictEqual(await p.readFile(path + '.bak', 'hex'), 'e6b18900ff')
await p.unlink(path + '.bak')
assert.strictEqual(await p.lstat(path + '.bak', {throwIfNoEntry:false}), undefined)
await assert.rejects(p.rmdir('/data/nested'), {code:'ENOTEMPTY'})
assert.throws(() => fs.writeFileSync(path, bytes, {flag:'wx'}), {code:'EEXIST'})
assert.throws(() => fs.readFileSync('/data/'+'界'.repeat(43)), {code:'EACCES'})
await assert.rejects(Bun.write('/package/file', bytes), {code:'EROFS'})
await fs.promises.rm('/data/nested', {recursive:true})
return !await file.exists()`,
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

func TestIOSNPMNodeSocket(t *testing.T) {
	root, _ := iosWorkerFixture(t, `const net = require('node:net'), {once} = require('events')
const server = net.createServer(peer => {
  peer.once('data', bytes => {
    if (!Buffer.isBuffer(bytes)) throw Error('expected binary')
    peer.end(Buffer.concat([bytes, Buffer.from([0, ++count])]))
  })
})
let count = 0
server.listen({host:'127.0.0.1', port:0})
await once(server, 'listening')
class CustomSocket extends net.Socket {
  send(bytes, last) { return last ? this.end(bytes) : this.write(bytes) }
}
const {port} = server.address(), client = new CustomSocket(), replies = []
if (!(port > 0) || !server.listening || net !== require('net')) throw Error('listen')
for (let n = 0; n < 2; n++) {
  const connected = once(client, 'connect'), closed = once(client, 'close')
  client.connect(port, 'localhost')
  await connected
  if (client.connecting || client.destroyed || client.remotePort !== port) throw Error('connect')
  const reply = once(client, 'data'), ended = once(client, 'end')
  const bytes = Buffer.from([255, 0, n])
  client.send(bytes, n === 1)
  bytes[0] = 1
  replies.push((await reply)[0].toString('hex'))
  await ended
  await closed
  if (!client.destroyed || client.bytesRead !== 5 || client.bytesWritten !== 3) throw Error('close')
}
const last = net.createConnection({host:'localhost',port}), order = []
await once(last,'connect')
last.on('close', () => order.push('socket'))
const stopped = once(server, 'close')
server.close(() => order.push('server'))
last.destroy().destroy()
await stopped
if (server.address() !== null || server.listening || order.join() !== 'socket,server') throw Error('server close')
return {output:replies.join(',')}`)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	answer, err := mobileRunTool(ctx, root, "run", json.RawMessage(`{}`), "test")
	if err != nil || answer.Text != "ff00000001,ff00010002" {
		t.Fatalf("socket replies: %q, %v", answer.Text, err)
	}
}

func TestIOSNPMNodeSocketBoundaries(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	vm, err := mobileLoadScoped(ctx, `const net = require('net')
let old, client
module.exports.onRequest = async mode => {
  const host = '127.0.0.1', port = 3001, server = new net.Server()
  const denied = fn => { try { fn() } catch { return true }; return false }
  if (old && (old.listening || !client.destroyed || !denied(() => client.write('late')))) return false
  if (!denied(() => net.createConnection(port, host)) || mobileIO('socketConnect',host,String(port)) !== '!ECONNREFUSED') return false
  server.listen(port, host)
  for (const disabled of [() => server.listen(port, host), () => net.createServer().listen(port, host),
    () => net.createServer().listen(0), () => net.connect(port), () => net.connect({port}),
    () => net.connect('/tmp/demo'), () => net.connect({host,port,path:'/tmp/demo'}),
    () => new net.Socket({fd:1}), () => net.connect({host,port,lookup(){}}),
    () => net.connect(0,host), () => net.connect(65536,host), () => net.connect('3001',host)]) {
    if (!denied(disabled)) return false
  }
  for (const target of ['0.0.0.0', '192.0.2.1', '127.0.0.2', 'example.test', 'localhost.', '', 'localhost\0']) {
    if (!denied(() => net.connect(port,target)) || !denied(() => net.createServer().listen(0,target)) ||
        mobileIO('socketConnect',target,String(port)) !== '!ENOTSUP') return false
  }
  old = server
  client = net.createConnection({host,port})
  await require('events').once(client,'connect')
  if (!denied(() => client.write(Buffer.alloc(16385)))) return false
  if (mode === 'fail') throw Error('abandon connection')
  return true
}`, "fixture.tools.js", "")
	if err != nil {
		t.Fatal(err)
	}
	for _, mode := range []string{"success", "fail", "retry"} {
		var result struct{ Body bool }
		err := vm.call(ctx, "onRequest", map[string]any{"body": mode}, &result)
		if (mode == "fail") != (err != nil) || err == nil && !result.Body || vm.sockets != nil {
			t.Fatalf("socket scope %s: %+v, %v", mode, result, err)
		}
	}
}

func TestIOSNPMNodeSocketIsolation(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var owner, other mobileSockets
	defer owner.close()
	defer other.close()
	endpoint := func(i int) string { return [...]string{"", "localhost", "3131"}[i] }
	for _, op := range []string{"socketListen", "socketConnect"} {
		if _, err := owner.io(ctx, op, endpoint); err != nil {
			t.Fatal(err)
		}
	}
	if len(owner.pairs) != 1 {
		t.Fatal("missing TCP pair")
	}
	if _, err := other.io(ctx, "socketConnect", endpoint); err != nil || other.dials != 0 || len(other.pairs) != 0 {
		t.Fatal("another invocation reached the listener")
	}
	for id, pair := range owner.pairs {
		write := func(i int) string { return [...]string{"", id, "0", "00ff"}[i] }
		if _, err := other.io(ctx, "socketWrite", write); err != nil || other.writes != 0 {
			t.Fatal("connection handle crossed invocation boundary")
		}
		owner.bytes = mobileSocketBudget - 1
		if _, err := owner.io(ctx, "socketWrite", write); err != nil || owner.writes != 0 {
			t.Fatal("exceeded native byte budget")
		}
		owner.dials = mobileSocketDials
		if _, err := owner.io(ctx, "socketConnect", endpoint); err != nil || len(owner.pairs) != 1 {
			t.Fatal("exceeded native dial budget")
		}
		cancel()
		if _, err := owner.io(ctx, "socketWrite", write); err != context.Canceled {
			t.Fatalf("write after cancellation: %v", err)
		}
		owner.close()
		for _, conn := range pair.conn {
			if conn.SetDeadline(time.Now()) == nil {
				t.Fatal("TCP endpoint was not closed")
			}
		}
	}
	if len(owner.ports) != 0 || len(owner.pairs) != 0 {
		t.Fatal("leaked socket resources")
	}
}

func TestIOSNPMNodeTimerLifetime(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	vm, err := mobileLoad(ctx, `const timers = require('node:timers')
let first = true, leaked = false
module.exports.onRequest = async () => {
  if (first) {
    first = false
    const fail = () => { leaked = true }
    timers.setImmediate(fail).unref()
    timers.setInterval(fail, 1)
    globalThis.setTimeout(fail, 1).unref()
    return true
  }
  await timers.promises.setTimeout(10)
  return !leaked
}`, "")
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		var result struct{ Body bool }
		if err := vm.call(ctx, "onRequest", map[string]any{}, &result); err != nil || !result.Body {
			t.Fatalf("timer lifetime call %d: %+v, %v", i, result, err)
		}
	}
}

func TestIOSNPMNodeTimerFailureIsolation(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	vm, err := mobileLoad(ctx, `const timers = require('timers'), controller = new AbortController()
let first = true, leaked = false
module.exports.onRequest = async () => {
  if (first) {
    first = false
    timers.setImmediate(() => { throw Error('callback failure') })
    timers.setImmediate(() => { leaked = true })
    await timers.promises.setTimeout(30000, null, {signal:controller.signal}).catch(() => { leaked = true })
    return false
  }
  controller.abort()
  await timers.promises.scheduler.yield()
  return !leaked
}`, "")
	if err != nil {
		t.Fatal(err)
	}
	if err = vm.call(ctx, "onRequest", map[string]any{}, nil); err == nil || ctx.Err() != nil {
		t.Fatalf("expected callback failure, got %v, context %v", err, ctx.Err())
	}
	var result struct{ Body bool }
	if err = vm.call(ctx, "onRequest", map[string]any{}, &result); err != nil || !result.Body {
		t.Fatalf("timer failure leaked into next request: %+v, %v", result, err)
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
	iosWorkerFile(t, root, "timers.js", `import {setImmediate} from 'node:timers'
import {equal} from 'assert'
import proc from 'node:process'
import {readdirSync} from 'node:fs'
equal('1', 1)
if (!readdirSync('/package').includes('timers.js')) throw Error('worker resource')
setImmediate(v => proc.stdout.write(v), 'ready')`)
	raw, err = vm.startWorker("run", `["timers.js"]`)
	if err != nil || json.Unmarshal([]byte(raw), &result) != nil || result != (iosWorkerResult{Stdout: "ready"}) {
		t.Fatalf("unexpected timer worker result: %q, %v", result.Stdout, err)
	}
	iosWorkerFile(t, root, "socket.js", `require('node:net').createServer().listen(0,'127.0.0.1')`)
	if _, err := vm.startWorker("run", `["socket.js"]`); err == nil {
		t.Fatal("worker opened a socket")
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
