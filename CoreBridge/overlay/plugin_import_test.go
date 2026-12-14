package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/yetone/magpie/internal/gwmw"
	"github.com/yetone/magpie/internal/middleware"
	"github.com/yetone/magpie/internal/plugin"
	"github.com/yetone/magpie/internal/pluginrt"
	"github.com/yetone/magpie/internal/settings"
)

func prepareIOSPluginImportTest(t *testing.T) {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, "config"))
	t.Setenv("XDG_CACHE_HOME", filepath.Join(home, "cache"))
	t.Setenv("XDG_DATA_HOME", filepath.Join(home, "data"))
	t.Setenv("XDG_STATE_HOME", filepath.Join(home, "state"))
	t.Setenv("MAGPIE_BUN", filepath.Join(home, "missing-bun"))
	t.Cleanup(func() {
		plugin.Settle()
		middleware.Reload()
	})
	if err := os.MkdirAll(settings.Dir(), 0700); err != nil {
		t.Fatal(err)
	}
	if _, err := plugin.LoadNow(); err != nil {
		t.Fatal(err)
	}
	middleware.Reload()
}

type iosPluginZIPTestEntry struct {
	name string
	data []byte
	mode os.FileMode
}

func iosPluginTestZIP(t *testing.T, entries []iosPluginZIPTestEntry) []byte {
	t.Helper()
	var buffer bytes.Buffer
	writer := zip.NewWriter(&buffer)
	for _, entry := range entries {
		header := &zip.FileHeader{Name: entry.name, Method: zip.Deflate}
		if entry.mode != 0 {
			header.SetMode(entry.mode)
		}
		output, err := writer.CreateHeader(header)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := output.Write(entry.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return append([]byte(nil), buffer.Bytes()...)
}

func iosPluginTestPackageEntries() []iosPluginZIPTestEntry {
	return []iosPluginZIPTestEntry{
		{name: "package.json", data: []byte(`{"name":"bundle-test","main":"./main.js"}`)},
		{name: "main.js", data: []byte(`export default { server() { return { tool: {} } } }`)},
	}
}

func iosPluginEntries(t *testing.T) []plugin.Entry {
	t.Helper()
	list, err := plugin.LoadNow()
	if err != nil {
		t.Fatal(err)
	}
	return list.Plugins
}

func waitIOSGatewayState(t *testing.T, ctx context.Context, spec string, calls uint64) plugin.GatewayState {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if state, ok := plugin.GatewayStates(ctx)[spec]; ok && state.Calls >= calls {
			return state
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("gateway state for %q did not reach %d calls", spec, calls)
	return plugin.GatewayState{}
}

func iosRequest(t *testing.T, wantRun bool) map[string]any {
	t.Helper()
	run := (middleware.Chain{}).Begin(gwmw.Info{Protocol: "openai", Model: "gpt-test", Path: "/v1/chat/completions"})
	if !wantRun {
		if run != nil {
			defer run.End()
			body, reject := run.Request([]byte(`{"model":"gpt-test"}`))
			if reject != nil || string(body) != `{"model":"gpt-test"}` {
				t.Fatalf("disabled chain changed request: %s, %v", body, reject)
			}
			t.Fatal("disabled middleware chain still began")
		}
		return nil
	}
	if run == nil {
		t.Fatal("enabled middleware chain did not begin")
	}
	body, reject := run.Request([]byte(`{"model":"gpt-test"}`))
	run.End()
	if reject != nil {
		t.Fatalf("request rejected: %+v", reject)
	}
	var got map[string]any
	if err := json.Unmarshal(body, &got); err != nil {
		t.Fatalf("request body is not JSON: %s: %v", body, err)
	}
	return got
}

func TestIOSPluginBundleRejectsUnsafeZIPEntries(t *testing.T) {
	cases := []struct {
		name   string
		entry  iosPluginZIPTestEntry
		second *iosPluginZIPTestEntry
	}{
		{name: "traversal", entry: iosPluginZIPTestEntry{name: "../escape.js", data: []byte("x")}},
		{name: "absolute", entry: iosPluginZIPTestEntry{name: "/escape.js", data: []byte("x")}},
		{name: "backslash", entry: iosPluginZIPTestEntry{name: `folder\\escape.js`, data: []byte("x")}},
		{name: "duplicate", entry: iosPluginZIPTestEntry{name: "main.js", data: []byte("x")}},
		{name: "symlink", entry: iosPluginZIPTestEntry{name: "link.js", data: []byte("main.js"), mode: os.ModeSymlink | 0777}},
		{name: "file-directory-conflict", entry: iosPluginZIPTestEntry{name: "folder", data: []byte("x")}, second: &iosPluginZIPTestEntry{name: "folder/child.js", data: []byte("x")}},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			entries := append(iosPluginTestPackageEntries(), test.entry)
			if test.second != nil {
				entries = append(entries, *test.second)
			}
			if _, err := readIOSPluginBundle(iosPluginTestZIP(t, entries)); err == nil {
				t.Fatalf("unsafe ZIP entry %q was accepted", test.entry.name)
			}
		})
	}
}

func TestIOSPluginBundleRejectsInvalidManifestAndSource(t *testing.T) {
	cases := []struct {
		name     string
		manifest []byte
		source   []byte
	}{
		{name: "invalid-manifest-utf8", manifest: []byte{0xff}, source: []byte("export default {}")},
		{name: "nul-manifest", manifest: []byte{'{', 0, '}'}, source: []byte("export default {}")},
		{name: "duplicate-manifest-key", manifest: []byte(`{"main":"main.js","main":"main.js"}`), source: []byte("export default {}")},
		{name: "invalid-source-utf8", manifest: []byte(`{"main":"main.js"}`), source: []byte{0xff}},
		{name: "nul-source", manifest: []byte(`{"main":"main.js"}`), source: []byte{'a', 0, 'b'}},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			entries := []iosPluginZIPTestEntry{
				{name: "package.json", data: test.manifest},
				{name: "main.js", data: test.source},
			}
			if _, err := readIOSPluginBundle(iosPluginTestZIP(t, entries)); err == nil {
				t.Fatal("invalid manifest or source was accepted")
			}
		})
	}
}

func TestIOSPluginBundleEnforcesZIPSizeAndEntryLimits(t *testing.T) {
	if _, err := readIOSPluginBundle(make([]byte, iosPluginBundleMaxBytes+1)); err == nil {
		t.Fatal("oversized compressed ZIP was accepted")
	}
	tooMany := make([]iosPluginZIPTestEntry, iosPluginBundleMaxFiles+1)
	for i := range tooMany {
		tooMany[i] = iosPluginZIPTestEntry{name: "file-" + strconv.Itoa(i) + ".txt"}
	}
	if _, err := readIOSPluginBundle(iosPluginTestZIP(t, tooMany)); err == nil {
		t.Fatal("ZIP with more than 256 entries was accepted")
	}
	withinLimit := append(iosPluginTestPackageEntries(), make([]iosPluginZIPTestEntry, iosPluginBundleMaxFiles-2)...)
	for i := 2; i < len(withinLimit); i++ {
		withinLimit[i] = iosPluginZIPTestEntry{name: "file-" + strconv.Itoa(i) + ".txt"}
	}
	if _, err := readIOSPluginBundle(iosPluginTestZIP(t, withinLimit)); err != nil {
		t.Fatalf("ZIP with exactly 256 entries was rejected: %v", err)
	}
	expanded := append(iosPluginTestPackageEntries(), iosPluginZIPTestEntry{name: "payload.bin", data: bytes.Repeat([]byte("a"), iosPluginBundleMaxExpandedBytes+1)})
	if _, err := readIOSPluginBundle(iosPluginTestZIP(t, expanded)); err == nil {
		t.Fatal("ZIP expanding beyond 30 MiB was accepted")
	}
}

func TestIOSPluginBundleBuildMatchesProviderHostContract(t *testing.T) {
	prepareIOSPluginImportTest(t)
	entries := []iosPluginZIPTestEntry{
		{name: "package.json", data: []byte(`{"name":"bundle-test","exports":{"./server":{"import":"./server.ts"}},"main":"./main.js"}`)},
		{name: "server.ts", data: []byte(`import { marker } from "./dep.ts"; export default { async server() { return { marker } } }`)},
		{name: "dep.ts", data: []byte(`export const marker = "bundled-dependency"`)},
		{name: "main.js", data: []byte(`export default { server() { return {} } }`)},
	}
	archive := iosPluginTestZIP(t, entries)
	parsed, err := readIOSPluginBundle(archive)
	if err != nil {
		t.Fatal(err)
	}
	if parsed.entry != "server.ts" {
		t.Fatalf("resolved entry = %q, want exports ./server before main", parsed.entry)
	}
	spec, name, err := writeIOSPluginBundle(archive)
	if err != nil {
		t.Fatal(err)
	}
	if name != "bundle-test" || filepath.Dir(spec) != filepath.Join(settings.Dir(), "ios-plugins") {
		t.Fatalf("unexpected package registration target: name=%q spec=%q", name, spec)
	}
	directory := filepath.Base(spec)
	digest := strings.TrimPrefix(directory, "bundle-")
	if directory != "bundle-"+digest || len(digest) != 64 || strings.Trim(digest, "0123456789abcdef") != "" {
		t.Fatalf("package directory is not bundle- plus a 64-character lowercase digest: %q", directory)
	}
	manifestBytes, err := os.ReadFile(filepath.Join(spec, "package.json"))
	if err != nil {
		t.Fatal(err)
	}
	var manifest map[string]any
	if err := json.Unmarshal(manifestBytes, &manifest); err != nil {
		t.Fatal(err)
	}
	if manifest["main"] != "bundle.js" || manifest["type"] != "commonjs" {
		t.Fatalf("unexpected Provider host manifest: %v", manifest)
	}
	exports, ok := manifest["exports"].(map[string]any)
	if !ok || exports["./server"] != "./bundle.js" {
		t.Fatalf("unexpected OpenCode server export: %v", manifest["exports"])
	}
	bundle, err := os.ReadFile(filepath.Join(spec, "bundle.js"))
	if err != nil || len(bundle) == 0 || len(bundle) > iosPluginBundleOutputMaxBytes || !strings.Contains(string(bundle), "bundled-dependency") {
		t.Fatalf("bundle output does not include dependency closure: size=%d err=%v", len(bundle), err)
	}
	if _, err := os.Stat(filepath.Join(spec, "package.source.json")); err != nil {
		t.Fatalf("original package metadata was not preserved: %v", err)
	}
	again, _, err := writeIOSPluginBundle(archive)
	if err != nil || again != spec {
		t.Fatalf("package import is not content-address stable: first=%q second=%q err=%v", spec, again, err)
	}
}

func TestIOSPluginBundleStandaloneAndWrapped(t *testing.T) {
	prepareIOSPluginImportTest(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	source, err := os.ReadFile(filepath.Join("testdata", "Echo.bundle.js"))
	if err != nil {
		t.Fatal(err)
	}
	standalone, err := iosStandaloneArchive(source)
	if err != nil {
		t.Fatal(err)
	}
	wrapped := iosPluginTestZIP(t, []iosPluginZIPTestEntry{
		{name: "example/package.json", data: []byte(`{"name":"wrapped","main":"bundle.js"}`)},
		{name: "example/bundle.js", data: source},
		{name: "example/", mode: os.ModeDir | 0755},
	})
	for _, archive := range [][]byte{standalone, wrapped} {
		imported, err := importIOSPluginBundle(archive)
		if err != nil || !imported.Enabled {
			t.Fatalf("bundle not enabled: %v", err)
		}
		answer, err := plugin.RunTool(ctx, imported.Spec, "hello", json.RawMessage(`{}`), "test")
		if err != nil || answer.Text != "hello" {
			t.Fatalf("tool returned %+v, err=%v", answer, err)
		}
		answer, err = plugin.RunTool(ctx, imported.Spec, "hello", json.RawMessage(`{"text":"喜鹊"}`), "test")
		if err != nil || answer.Text != "喜鹊" {
			t.Fatalf("echo returned %+v, err=%v", answer, err)
		}
		again, err := importIOSPluginBundle(archive)
		if err != nil || again.Spec != imported.Spec || !again.Enabled {
			t.Fatalf("duplicate import failed: %v", err)
		}
	}
	if _, err := iosStandaloneArchive([]byte{0xff, 0}); err == nil {
		t.Fatal("accepted binary bundle source")
	}
}

func TestIOSPluginBundleProviderRoundTrip(t *testing.T) {
	prepareIOSPluginImportTest(t)
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/chat/completions" || r.Method != http.MethodPost || r.Header.Get("Authorization") != "Bearer local-fixture" || r.Header.Get("X-Bundle-Fixture") != "yes" || r.Header.Get("X-Magpie-Work-Dir") != "" {
			t.Error("unexpected request from the bundled provider")
		}
		w.Header().Set("Content-Type", "text/event-stream")
		_, _ = io.WriteString(w, "data: ok\n\ndata: [DONE]\n\n")
	}))
	defer server.Close()
	archive := iosPluginTestZIP(t, []iosPluginZIPTestEntry{
		{name: "package.json", data: []byte(`{"name":"ios-fixture","exports":{"./server":"./src/main.ts"}}`)},
		{name: "src/config.ts", data: []byte(`export const base: string = ` + strconv.Quote(server.URL+"/v1"))},
		{name: "src/main.ts", data: []byte(`import {base} from './config'; export default {async server(){return {
			auth:{provider:'ios-fixture',methods:[{type:'api',label:'Key'}],loader:async getAuth=>({apiKey:(await getAuth()).key,baseURL:base,headers:{'X-Bundle-Fixture':'yes'}})},
			provider:{id:'ios-fixture',name:'Fixture',npm:'@ai-sdk/openai-compatible',api:base,models:{demo:{name:'Demo',limit:{context:8192,output:512}}}},
			tool:{hello:{args:{},execute:async()=> 'ok'}}
		}}}`)},
	})
	imported, err := importIOSPluginBundle(archive)
	if err != nil || !imported.Enabled || !plugin.HasMobileBundle() {
		t.Fatalf("could not activate local ZIP: %v", err)
	}
	for i := 0; i < 2; i++ {
		loaded, err := plugin.Plugins(ctx)
		if err != nil || len(loaded) != 1 || loaded[0].Error != "" || len(loaded[0].Tools) != 1 || len(loaded[0].Provides) != 1 {
			t.Fatalf("plugin discovery %d: %+v %v", i, loaded, err)
		}
	}
	providers, err := plugin.Providers(ctx)
	if err != nil || len(providers) != 1 || providers[0].ID != "ios-fixture" || len(providers[0].Models) != 1 || providers[0].Models[0].ID != "demo" {
		t.Fatalf("provider discovery: %+v %v", providers, err)
	}
	saved, err := plugin.APIKey(ctx, "ios-fixture", 0, nil, "local-fixture", plugin.NewAccount)
	if err != nil || saved.Account == "" {
		t.Fatalf("API key sign-in failed: %v", err)
	}
	options, err := plugin.LoaderOptions(ctx, saved.Provider, saved.Account)
	if err != nil || options.BaseURL != server.URL+"/v1" || options.APIKey != "local-fixture" {
		t.Fatalf("provider loader failed: %v", err)
	}
	request := plugin.FetchRequest{Provider: saved.Provider, Account: saved.Account, NPM: providers[0].NPM, Model: "demo", Proxy: "direct", URL: options.BaseURL + "/chat/completions", Headers: map[string]string{"X-Magpie-Work-Dir": "private"}, Body: []byte(`{"model":"demo"}`)}
	reply, err := plugin.Fetch(ctx, request)
	if err != nil {
		t.Fatal(err)
	}
	defer reply.Body.Close()
	body, err := io.ReadAll(reply.Body)
	if err != nil || reply.StatusCode != http.StatusOK || string(body) != "data: ok\n\ndata: [DONE]\n\n" {
		t.Fatalf("provider response failed: %v", err)
	}
	if err := plugin.SetOff(imported.Spec, true); err != nil || plugin.HasMobileBundle() {
		t.Fatalf("bundle stayed active: %v", err)
	}
	again, err := importIOSPluginBundle(archive)
	if err != nil || again.Enabled || again.Spec != imported.Spec || len(iosPluginEntries(t)) != 1 {
		t.Fatalf("reimport lost the disabled state: %v", err)
	}
}

func TestIOSPluginImportRejectsBeforeListMutation(t *testing.T) {
	prepareIOSPluginImportTest(t)
	before := iosPluginEntries(t)
	invalid := []struct {
		name   string
		source string
	}{
		{"../escape.middleware.js", `export function onRequest(body) { return body; }`},
		{"not-a-plugin.js", `export function onRequest(body) { return body; }`},
		{"malformed.middleware.js", `export function onRequest( {`},
		{"no-hooks.middleware.js", `export const label = "not a hook";`},
		{"oversized.middleware.js", strings.Repeat("x", iosPluginMaxBytes+1)},
		{"bare-import.middleware.js", `import fs from "node:fs"; export function onRequest(body) { return body; }`},
		{"outside-import.middleware.js", `import value from "../outside.mjs"; export function onRequest(body) { return value; }`},
		{"pi-provider.middleware.js", `export const provider = "@earendil-works/pi-coding-agent"; export function onRequest(body) { return body; }`},
		{"invalid-strategy.gateway.js", `export const onRequest = body => body; export const strategies = { invalid: 1 };`},
	}
	for _, test := range invalid {
		t.Run(test.name, func(t *testing.T) {
			if _, err := importIOSPlugin(test.name, test.source); err == nil {
				t.Fatalf("invalid plugin %q was accepted", test.name)
			}
			after := iosPluginEntries(t)
			if !reflect.DeepEqual(before, after) {
				t.Fatalf("invalid plugin changed list: before=%+v after=%+v", before, after)
			}
		})
	}
}

func TestIOSPluginImportRunsAndIsIdempotentAcrossOffOn(t *testing.T) {
	prepareIOSPluginImportTest(t)
	const source = `export function onRequest(body) { body.imported = "native"; return body; }`
	first, err := importIOSPlugin("local.middleware.js", source)
	if err != nil {
		t.Fatal(err)
	}
	if first.URL != "/?view=plugins" || first.Name != "local.middleware.js" || first.Spec == "" {
		t.Fatalf("unexpected import result: %+v", first)
	}
	payload, err := json.Marshal(first)
	if err != nil {
		t.Fatal(err)
	}
	var response map[string]any
	if err := json.Unmarshal(payload, &response); err != nil || response["url"] != "/?view=plugins" || response["name"] != first.Name || response["spec"] != first.Spec || response["enabled"] != true || response["error"] != nil {
		t.Fatalf("unexpected native import JSON %s: %v", payload, err)
	}
	digest := sha256.Sum256([]byte(source))
	wantPath := filepath.Join(settings.Dir(), "ios-plugins", hex.EncodeToString(digest[:]), "local.middleware.js")
	if first.Spec != wantPath {
		t.Fatalf("stored spec = %q, want %q", first.Spec, wantPath)
	}
	if got := iosRequest(t, true)["imported"]; got != "native" {
		t.Fatalf("onRequest did not execute: imported=%v", got)
	}
	if entries := iosPluginEntries(t); len(entries) != 1 {
		t.Fatalf("first import registered %d entries", len(entries))
	}
	if err := plugin.SetOff(first.Spec, true); err != nil {
		t.Fatal(err)
	}
	middleware.Reload()
	if _, err := pluginrt.Refresh(); err != nil {
		t.Fatal(err)
	}
	if iosRequest(t, false) != nil {
		t.Fatal("off plugin changed the request")
	}
	second, err := importIOSPlugin("local.middleware.js", source)
	if err != nil {
		t.Fatal(err)
	}
	entries := iosPluginEntries(t)
	if len(entries) != 1 || entries[0].Spec != first.Spec || !entries[0].Off || second.Spec != first.Spec || second.Enabled {
		t.Fatalf("repeat import duplicated or enabled an off plugin: result=%+v entries=%+v", second, entries)
	}
	if err := plugin.SetOff(second.Spec, false); err != nil {
		t.Fatal(err)
	}
	middleware.Reload()
	if _, err := pluginrt.Refresh(); err != nil {
		t.Fatal(err)
	}
	if got := iosRequest(t, true)["imported"]; got != "native" {
		t.Fatalf("on did not restore execution: imported=%v", got)
	}
}

func TestIOSPluginImportAcceptsDefaultHooksStrategiesAndUsage(t *testing.T) {
	prepareIOSPluginImportTest(t)
	cases := []struct {
		name   string
		source string
	}{
		{"default.middleware.mjs", `export default { onRequest(body) { body.defaultExport = true; return body; } };`},
		{"strategy.gateway.js", `export const strategies = { local: { order(pool) { return pool; } } };`},
		{"usage.gateway.mjs", `export function onUsage(row) { return row; }`},
	}
	for _, test := range cases {
		if _, err := importIOSPlugin(test.name, test.source); err != nil {
			t.Fatalf("valid module %q rejected: %v", test.name, err)
		}
	}
	entries := iosPluginEntries(t)
	if len(entries) != len(cases) {
		t.Fatalf("registered %d valid imports, want %d", len(entries), len(cases))
	}
	if got := iosRequest(t, true)["defaultExport"]; got != true {
		t.Fatalf("default-exported onRequest did not execute: %v", got)
	}
	if middleware.On() != len(cases) {
		t.Fatalf("middleware count = %d, want %d", middleware.On(), len(cases))
	}
}

func bunReference(t *testing.T, name, source, invoke string) []byte {
	t.Helper()
	dir := t.TempDir()
	packageDir := filepath.Join(dir, "node_modules", "@opencode-ai", "plugin")
	if err := os.MkdirAll(packageDir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(packageDir, "package.json"), []byte(`{"type":"module","exports":"./index.js"}`), 0600); err != nil {
		t.Fatal(err)
	}
	stub := `export const tool = Object.assign(def => def, {schema:{string:()=>({type:"string"})}});`
	if err := os.WriteFile(filepath.Join(packageDir, "index.js"), []byte(stub), 0600); err != nil {
		t.Fatal(err)
	}
	pluginFile := filepath.Join(dir, name)
	if err := os.WriteFile(pluginFile, []byte(source), 0600); err != nil {
		t.Fatal(err)
	}
	runner := "const plugin = await import(" + strconv.Quote((&url.URL{Scheme: "file", Path: pluginFile}).String()) + ");\n" + invoke
	runnerFile := filepath.Join(dir, "reference.mjs")
	if err := os.WriteFile(runnerFile, []byte(runner), 0600); err != nil {
		t.Fatal(err)
	}
	output, err := exec.Command("bun", runnerFile).CombinedOutput()
	if err != nil {
		t.Fatalf("desktop Bun reference failed: %v: %s", err, output)
	}
	return output
}

func TestIOSBunHooksTypeScriptExecutes(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `export function onRequest(body: Record<string, unknown>) { body.native = "hooks-ts"; return body; }`
	imported, err := importIOSPlugin("native.hooks.ts", source)
	if err != nil {
		t.Fatal(err)
	}
	reference := bunReference(t, "native.hooks.ts", source, `console.log(JSON.stringify(await plugin.onRequest({model:"gpt-test"})))`)
	var expected map[string]any
	if err := json.Unmarshal(reference, &expected); err != nil {
		t.Fatalf("desktop Bun output is invalid JSON: %s", reference)
	}
	ctx := context.Background()
	body := []byte(`{"model":"gpt-test"}`)
	info := plugin.GatewayContext{Protocol: "openai", Model: "gpt-test"}
	checkMobileSwitch(t, imported, source, func(on bool) {
		run := plugin.GatewayBegin(ctx, body, info)
		if !on {
			if plugin.HasGateway() {
				t.Fatal("disabled hook remained in the gateway")
			}
			if run != nil {
				run.Close()
				t.Fatal("disabled request hook still began")
			}
			return
		}
		if run == nil {
			t.Fatal("TypeScript request hook was not discovered")
		}
		defer run.Close()
		var got map[string]any
		if err := json.Unmarshal(run.Body, &got); err != nil || got["native"] != "hooks-ts" {
			t.Fatalf("TypeScript request hook output = %s, error = %v", run.Body, err)
		}
		if !reflect.DeepEqual(got, expected) {
			t.Fatalf("desktop Bun and iPhone hook differ: Bun=%v iPhone=%v", expected, got)
		}
		run.Finish(ctx, nil, true)
	})
}

func TestIOSBunHookPreservesProtectedFields(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `export function onRequest(body) { body.model = "changed"; body.stream = false; body.tools = []; body.config.tools = []; return body; }`
	imported, err := importIOSPlugin("protected.hooks.js", source)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	body := []byte(`{"model":"gpt-test","stream":true,"tools":[{"type":"function"}],"config":{"tools":["native"]}}`)
	run := plugin.GatewayBegin(ctx, body, plugin.GatewayContext{Protocol: "openai", Model: "gpt-test"})
	if run == nil {
		t.Fatal("request hook was not discovered")
	}
	defer run.Close()
	if string(run.Body) != string(body) {
		t.Fatalf("protected request fields changed: %s", run.Body)
	}
	state := waitIOSGatewayState(t, ctx, imported.Spec, 1)
	if state.Failures != 1 || state.LastOutcome != "invalid" {
		t.Fatalf("protected rewrite outcome = %+v", state)
	}
}

func TestIOSBunHookTimeoutReturnsOriginalRequest(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `export async function onRequest(body) { await Bun.sleep(5000); body.native = "late"; return body; }`
	imported, err := importIOSPlugin("timeout.hooks.js", source)
	if err != nil {
		t.Fatal(err)
	}
	if err := plugin.SetOptions(imported.Spec, map[string]any{"gatewayTimeoutMs": 100}); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	body := []byte(`{"model":"gpt-test"}`)
	start := time.Now()
	run := plugin.GatewayBegin(ctx, body, plugin.GatewayContext{Protocol: "openai", Model: "gpt-test"})
	if elapsed := time.Since(start); elapsed > time.Second {
		t.Fatalf("hook exceeded its deadline: %v", elapsed)
	}
	if run == nil || string(run.Body) != string(body) {
		t.Fatalf("timed out hook changed or lost original request: %v", run)
	}
	run.Close()
	state := plugin.GatewayStates(ctx)[imported.Spec]
	if state.Calls != 1 || state.Failures != 1 || state.LastOutcome != "timeout" {
		t.Fatalf("timeout outcome = %+v", state)
	}
}

func TestIOSBunToolFactoryUsesIsolatedFileStateDuringValidation(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `import { tool } from "@opencode-ai/plugin"; export default async () => { const exists = await Bun.file("settings.json").exists(); return { tool: { state: tool({ args: {}, async execute() { return String(exists); } }) } }; }`
	imported, err := importIOSPlugin("file-check.tools.ts", source)
	if err != nil {
		t.Fatal(err)
	}
	answer, err := plugin.RunTool(context.Background(), imported.Spec, "state", json.RawMessage(`{}`), "native-test")
	if err != nil || answer.Text != "false" {
		t.Fatalf("missing isolated file state: answer=%+v error=%v", answer, err)
	}
}

func TestIOSBunToolsOptionalAndDefaultParameters(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `import { tool } from "@opencode-ai/plugin"; export default async () => ({ tool: { echo: tool({ args: { optional: tool.schema.string().optional(), mode: tool.schema.string().default("fallback") }, async execute({ optional, mode }) { return JSON.stringify({ optional, mode }); } }) } });`
	imported, err := importIOSPlugin("optional.tools.ts", source)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	answer, err := plugin.RunTool(ctx, imported.Spec, "echo", json.RawMessage(`{}`), "native-test")
	if err != nil || answer.Text != `{"mode":"fallback"}` {
		t.Fatalf("omitted optional/default args: answer=%+v error=%v", answer, err)
	}
	answer, err = plugin.RunTool(ctx, imported.Spec, "echo", json.RawMessage(`{"optional":"given"}`), "native-test")
	if err != nil || answer.Text != `{"optional":"given","mode":"fallback"}` {
		t.Fatalf("provided optional arg: answer=%+v error=%v", answer, err)
	}
}

func TestIOSBunToolsServerExports(t *testing.T) {
	prepareIOSPluginImportTest(t)
	cases := []struct {
		name   string
		source string
		tool   string
	}{
		{"default-server.tools.ts", `import { tool } from "@opencode-ai/plugin"; export default { id: "default-server", async server() { return { tool: { defaultEcho: tool({ args: { value: tool.schema.string() }, async execute({ value }) { return value; } }) } }; } };`, "defaultEcho"},
		{"named-server.tools.ts", `import { tool } from "@opencode-ai/plugin"; export const named = { async server() { return { tool: { namedEcho: tool({ args: { value: tool.schema.string() }, async execute({ value }) { return value; } }) } }; } };`, "namedEcho"},
	}
	ctx := context.Background()
	for _, test := range cases {
		imported, err := importIOSPlugin(test.name, test.source)
		if err != nil {
			t.Fatalf("valid server export %q rejected: %v", test.name, err)
		}
		answer, err := plugin.RunTool(ctx, imported.Spec, test.tool, json.RawMessage(`{"value":"server"}`), "native-test")
		if err != nil || answer.Text != "server" {
			t.Fatalf("server export %q: answer=%+v error=%v", test.name, answer, err)
		}
	}
}

func TestIOSBunResponseHookUsesConfiguredTimeout(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `export function onRequest(body) { return body; } export async function onResponse(reply) { await Bun.sleep(1200); }`
	imported, err := importIOSPlugin("response-budget.hooks.js", source)
	if err != nil {
		t.Fatal(err)
	}
	if err := plugin.SetOptions(imported.Spec, map[string]any{"gatewayTimeoutMs": 1800}); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	body := []byte(`{"model":"gpt-test"}`)
	run := plugin.GatewayBegin(ctx, body, plugin.GatewayContext{Protocol: "openai", Model: "gpt-test"})
	if run == nil {
		t.Fatal("request hook was not discovered")
	}
	run.Finish(ctx, json.RawMessage(`{"ok":true}`), true, body)
	run.Close()
	state := waitIOSGatewayState(t, ctx, imported.Spec, 2)
	if state.Failures != 0 || state.LastOutcome != "ready" {
		t.Fatalf("configured response budget was not honored: %+v", state)
	}
}

func TestIOSBunResponseHookTimeoutIsRecorded(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `export function onRequest(body) { return body; } export async function onResponse(reply) { await Bun.sleep(5000); }`
	imported, err := importIOSPlugin("response-timeout.hooks.js", source)
	if err != nil {
		t.Fatal(err)
	}
	if err := plugin.SetOptions(imported.Spec, map[string]any{"gatewayTimeoutMs": 100}); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	body := []byte(`{"model":"gpt-test"}`)
	run := plugin.GatewayBegin(ctx, body, plugin.GatewayContext{Protocol: "openai", Model: "gpt-test"})
	if run == nil {
		t.Fatal("request hook was not discovered")
	}
	run.Finish(ctx, json.RawMessage(`{"ok":true}`), true, body)
	run.Close()
	state := waitIOSGatewayState(t, ctx, imported.Spec, 2)
	if state.Failures != 1 || state.LastOutcome != "timeout" {
		t.Fatalf("response timeout outcome = %+v", state)
	}
}

func checkMobileSwitch(t *testing.T, imported iosPluginImport, source string, check func(bool)) {
	t.Helper()
	if !imported.Enabled {
		t.Fatal("fresh plugin disabled")
	}
	check(true)
	if err := plugin.SetOff(imported.Spec, true); err != nil {
		t.Fatal(err)
	}
	check(false)
	again, err := importIOSPlugin(imported.Name, source)
	if err != nil || again.Spec != imported.Spec || again.Enabled || len(iosPluginEntries(t)) != 1 {
		t.Fatalf("disabled reimport = %+v, error = %v", again, err)
	}
	check(false)
	if err := plugin.SetOff(imported.Spec, false); err != nil {
		t.Fatal(err)
	}
	check(true)
}

func TestIOSBunToolsTypeScriptExecutes(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `import { tool } from "@opencode-ai/plugin"; export default async () => ({ tool: { echo: tool({ description: "Echo", args: { text: tool.schema.string() }, async execute({ text }) { return text; } }) } });`
	reference := bunReference(t, "native.tools.ts", source, `const tools = await plugin.default({}, {}); console.log(JSON.stringify({text:await tools.tool.echo.execute({text:"tools-ts"})}))`)
	var expected map[string]string
	if err := json.Unmarshal(reference, &expected); err != nil {
		t.Fatalf("desktop Bun output is invalid JSON: %s", reference)
	}
	imported, err := importIOSPlugin("native.tools.ts", source)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	checkMobileSwitch(t, imported, source, func(on bool) {
		list, err := plugin.Tools(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if on && (len(list) != 1 || list[0].Spec != imported.Spec || len(list[0].Tools) != 1 || list[0].Tools[0].Name != "echo") {
			t.Fatalf("unexpected tool list: %+v", list)
		}
		answer, err := plugin.RunTool(ctx, imported.Spec, "echo", json.RawMessage(`{"text":"tools-ts"}`), "native-test")
		if !on {
			if len(list) != 0 || err == nil || answer.Text != "" {
				t.Fatal("disabled tool remained available")
			}
			return
		}
		if err != nil || answer.Text != expected["text"] {
			t.Fatalf("Bun=%v iPhone=%+v error=%v", expected, answer, err)
		}
	})
}
