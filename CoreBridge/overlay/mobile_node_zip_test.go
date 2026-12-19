package main

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/yetone/magpie/internal/plugin"
)

func TestIOSPluginBundleNodeBuiltins(t *testing.T) {
	prepareIOSPluginImportTest(t)
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	archive := iosPluginTestZIP(t, []iosPluginZIPTestEntry{
		{name: "package.json", data: []byte(`{"name":"node-zip","main":"./src/main.ts"}`)},
		{name: "src/main.ts", data: []byte(`import {createRequire} from 'module'
import net from 'node:net'
import {promisify} from 'util'
import {EventEmitter, once} from 'node:events'
import {parse, stringify} from 'querystring'
import assert from 'assert/strict'
const local = createRequire(import.meta.url)
const family = promisify((ip: string, done) => done(null, net.isIP(ip)))
export default {async server() {return {tool:{check:{args:{}, async execute() {
  const result = local('node:util').format('%s:%d', local.resolve('node:net'), await family('2001:db8::1'))
  const bus = new EventEmitter()
  const ready = once(bus, 'ready')
  const tags = parse('tag=a+b&tag=%2B').tag
  assert.deepStrictEqual(tags, ['a b', '+'])
  assert.equal(local('node:querystring').encode, stringify)
  bus.emit('ready', stringify({tag:tags}))
  return result + ':' + (await ready)[0]
}}}}}}`)},
	})
	imported, err := importIOSPluginBundle(archive)
	if err != nil || !imported.Enabled {
		t.Fatalf("ZIP with node builtins not enabled: %v", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	answer, err := plugin.RunTool(ctx, imported.Spec, "check", json.RawMessage(`{}`), "test")
	if err != nil || answer.Text != "node:net:6:tag=a%20b&tag=%2B" {
		t.Fatalf("ZIP node tool: %q, %v", answer.Text, err)
	}
}
