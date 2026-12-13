package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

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
	if err := os.MkdirAll(settings.Dir(), 0700); err != nil {
		t.Fatal(err)
	}
	if _, err := plugin.LoadNow(); err != nil {
		t.Fatal(err)
	}
	middleware.Reload()
	t.Cleanup(middleware.Reload)
}

func iosPluginEntries(t *testing.T) []plugin.Entry {
	t.Helper()
	list, err := plugin.LoadNow()
	if err != nil {
		t.Fatal(err)
	}
	return list.Plugins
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

func TestIOSBunHooksTypeScriptExecutes(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `export function onRequest(body: Record<string, unknown>) { body.native = "hooks-ts"; return body; }`
	_, err := importIOSPlugin("native.hooks.ts", source)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	run := plugin.GatewayBegin(ctx, []byte(`{"model":"gpt-test"}`), plugin.GatewayContext{Protocol: "openai", Model: "gpt-test"})
	if run == nil {
		t.Fatal("TypeScript request hook was not discovered")
	}
	var got map[string]any
	if err := json.Unmarshal(run.Body, &got); err != nil || got["native"] != "hooks-ts" {
		t.Fatalf("TypeScript request hook output = %s, error = %v", run.Body, err)
	}
	run.Finish(ctx, nil, true)
	run.Close()
}

func TestIOSBunToolsTypeScriptExecutes(t *testing.T) {
	prepareIOSPluginImportTest(t)
	source := `import { tool } from "@opencode-ai/plugin"; export default async () => ({ tool: { echo: tool({ description: "Echo", args: { text: tool.schema.string() }, async execute({ text }) { return text; } }) } });`
	imported, err := importIOSPlugin("native.tools.ts", source)
	if err != nil {
		t.Fatal(err)
	}
	answer, err := plugin.RunTool(context.Background(), imported.Spec, "echo", json.RawMessage(`{"text":"tools-ts"}`), "native-test")
	if err != nil || answer.Text != "tools-ts" {
		t.Fatalf("TypeScript tool output = %+v, error = %v", answer, err)
	}
}
