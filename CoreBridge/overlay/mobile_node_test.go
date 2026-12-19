package plugin

import (
	"context"
	"encoding/json"
	"slices"
	"testing"
	"time"
)

func TestIOSNPMNodeBuiltins(t *testing.T) {
	for _, name := range []string{"module", "node:module", "net", "node:net", "util", "node:util"} {
		if !slices.Contains(IOSPluginModules(false), name) || slices.Contains(IOSPluginModules(true), name) || !iosWorkerBuiltin(name) {
			t.Fatalf("wrong bundle scope for %s", name)
		}
	}
	for _, name := range []string{"node:child_process", "child_process", "node:node:net", "module/extra", "node:tls"} {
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

func TestIOSNPMNodeRuntime(t *testing.T) {
	for name, body := range map[string]string{
		"module": `const mod = require('module')
const local = mod.createRequire(new URL('file:///package/src/index.js'))
if (mod !== local('node:module') || mod.Module !== mod || module.require('util') !== local('node:util')) return false
for (const id of mod.builtinModules) {
  if (!mod.isBuiltin(id) || !mod.isBuiltin('node:'+id) || local(id) !== require('node:'+id) || local.resolve('node:'+id) !== 'node:'+id) return false
}
for (const id of ['node:node:net', 'net/sub', 'node:tls', 'constructor', '__proto__', './x.js', '../x.json', '/package/x.js', 'file:///package/x.js', 'unknown', null]) {
  if (mod.isBuiltin(id)) return false
  try { local(id); return false } catch {}
  try { local.resolve(id); return false } catch {}
}
for (const base of ['../main.js', 'https://invalid.test/main.js', 'file://server/package/main.js', 'file:///package/%2e%2e/main.js', '/package/../tmp/x', '/outside.js', null]) {
  try { mod.createRequire(base); return false } catch {}
}
return !mod._load && !mod._resolveFilename`,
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
