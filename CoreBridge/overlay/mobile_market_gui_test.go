package gui

import (
	"context"
	"crypto/sha512"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/evanw/esbuild/pkg/api"
	"github.com/yetone/magpie/internal/gwmw"
	"github.com/yetone/magpie/internal/middleware"
	"github.com/yetone/magpie/internal/plugin"
	"github.com/yetone/magpie/internal/settings"
)

func TestMobileMarketAddInvokeRemove(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, "config"))
	t.Setenv("XDG_CACHE_HOME", filepath.Join(home, "cache"))
	t.Setenv("XDG_DATA_HOME", filepath.Join(home, "data"))
	t.Setenv("XDG_STATE_HOME", filepath.Join(home, "state"))
	t.Setenv("MAGPIE_BUN", filepath.Join(home, "missing-bun"))
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	t.Setenv("MAGPIE_PLUGIN_MARKET", "off")
	t.Cleanup(func() {
		plugin.SetIOSNPMInstaller(nil)
		plugin.Settle()
	})
	if _, err := plugin.LoadNow(); err != nil {
		t.Fatal(err)
	}

	const packageName = "@magpie/mobile-market-fixture"
	root := filepath.Join(settings.Dir(), "ios-plugins", "bundle-"+strings.Repeat("a", 64))
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "package.json"), []byte(`{"name":"@magpie/mobile-market-fixture","main":"bundle.js","exports":{"./server":"./bundle.js"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	source := `import { tool } from "@opencode-ai/plugin"; export default async function Plugin() { return { auth: { provider: "mobile-market-fixture", methods: [{type:"api",label:"API key"}] }, provider: { id:"mobile-market-fixture", name:"Mobile Market Fixture", npm:"@ai-sdk/openai-compatible", models: { "fixture-model": { id:"fixture-model", name:"Fixture Model", api:{id:"fixture-model",npm:"@ai-sdk/openai-compatible"}, limit:{context:8192,output:1024} } } }, tool: { greet: tool({description:"Greet",args:{name:tool.schema.string()},execute:async ({name}) => ({output:"Hello "+name})}) } } }`
	compiled := api.Transform(source, api.TransformOptions{Loader: api.LoaderJS, Format: api.FormatCommonJS, Target: api.ES2020, Platform: api.PlatformNeutral})
	if len(compiled.Errors) != 0 || len(compiled.Code) == 0 {
		t.Fatalf("transform plugin bundle: %v", compiled.Errors)
	}
	if err := os.WriteFile(filepath.Join(root, "bundle.js"), compiled.Code, 0600); err != nil {
		t.Fatal(err)
	}
	var installedSpec string
	plugin.SetIOSNPMInstaller(func(ctx context.Context, spec string) (string, string, error) {
		if err := ctx.Err(); err != nil {
			return "", "", err
		}
		installedSpec = spec
		return root, "", nil
	})

	mux := http.NewServeMux()
	pluginRoutes(mux, nil)
	request := func(method, path, body string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, "http://127.0.0.1:12345"+path, strings.NewReader(body))
		req.RemoteAddr = "127.0.0.1:12345"
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, req)
		return rec
	}
	decodeState := func(rec *httptest.ResponseRecorder) pluginsJSON {
		t.Helper()
		if rec.Code != http.StatusOK {
			t.Fatalf("plugin state request returned %d: %s", rec.Code, rec.Body.String())
		}
		var state pluginsJSON
		if err := json.Unmarshal(rec.Body.Bytes(), &state); err != nil {
			t.Fatalf("decode plugin state: %v; body=%s", err, rec.Body.String())
		}
		return state
	}

	addBody, err := json.Marshal(map[string]string{"spec": packageName})
	if err != nil {
		t.Fatal(err)
	}
	added := decodeState(request(http.MethodPost, "/api/plugins/add", string(addBody)))
	if installedSpec != packageName+"@latest" {
		t.Fatalf("local installer received %q, want %q", installedSpec, packageName+"@latest")
	}
	if len(added.Plugins) != 1 || added.Plugins[0].Spec != installedSpec || added.Plugins[0].Off {
		t.Fatalf("added plugin is missing or inactive: %+v", added.Plugins)
	}
	var providers []plugin.Provider
	if err := plugin.Call(context.Background(), "providers", map[string]any{}, &providers); err != nil || len(providers) != 1 || providers[0].ID != "mobile-market-fixture" {
		t.Fatalf("installed provider validation: providers=%+v err=%v", providers, err)
	}
	listed := decodeState(request(http.MethodGet, "/api/plugins", ""))
	if len(listed.Plugins) != 1 || listed.Plugins[0].Spec != installedSpec || listed.Plugins[0].Off {
		t.Fatalf("installed list is missing or inactive: %+v", listed.Plugins)
	}
	if len(listed.Plugins[0].Tools) != 1 || listed.Plugins[0].Tools[0].Name != "greet" {
		t.Fatalf("installed tool is not listed: %+v", listed.Plugins[0].Tools)
	}

	toolBody, err := json.Marshal(map[string]any{"spec": installedSpec, "name": "greet", "args": map[string]string{"name": "Magpie"}})
	if err != nil {
		t.Fatal(err)
	}
	toolResponse := request(http.MethodPost, "/api/plugins/try-tool", string(toolBody))
	if toolResponse.Code != http.StatusOK {
		t.Fatalf("tool invocation returned %d: %s", toolResponse.Code, toolResponse.Body.String())
	}
	var answer plugin.ToolAnswer
	if err := json.Unmarshal(toolResponse.Body.Bytes(), &answer); err != nil || answer.Text != "Hello Magpie" {
		t.Fatalf("tool answer = %+v, decode error = %v", answer, err)
	}

	removeBody, err := json.Marshal(map[string]string{"spec": installedSpec})
	if err != nil {
		t.Fatal(err)
	}
	removed := decodeState(request(http.MethodPost, "/api/plugins/remove", string(removeBody)))
	if len(removed.Plugins) != 0 {
		t.Fatalf("plugin remains installed after removal: %+v", removed.Plugins)
	}
	if target, ok := plugin.IOSPackageTarget(installedSpec); ok {
		t.Fatalf("package registry still maps %q to %q", installedSpec, target)
	}
	if _, err := os.Stat(root); !os.IsNotExist(err) {
		t.Fatalf("installed bundle still exists after removal: %v", err)
	}
}

func TestMobileMarketNPMMiddlewareTransformsRequestAndRemoves(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, "config"))
	t.Setenv("XDG_CACHE_HOME", filepath.Join(home, "cache"))
	t.Setenv("XDG_DATA_HOME", filepath.Join(home, "data"))
	t.Setenv("XDG_STATE_HOME", filepath.Join(home, "state"))
	t.Setenv("MAGPIE_BUN", filepath.Join(home, "missing-bun"))
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	t.Setenv("MAGPIE_PLUGIN_MARKET", "off")
	t.Cleanup(func() {
		plugin.SetIOSNPMInstaller(nil)
		plugin.Settle()
		middleware.Reload()
	})
	if _, err := plugin.LoadNow(); err != nil {
		t.Fatal(err)
	}
	const spec = "@magpie-community/middleware-param-override@0.1.0"
	const packageName = "@magpie-community/middleware-param-override"
	compressed, err := os.ReadFile(os.Getenv("MAGPIE_TEST_MIDDLEWARE_TGZ"))
	if err != nil {
		t.Fatal(err)
	}
	const integrity = "sha512-Y/ZjfsJAW1YT/n+R0O/jRDr7gH34Lv1YK9Z6TG0p8+Eo+Y4G/G99Nj/5K7MGV7YvxW5Zt40OzqELE9yfrI5jIQ=="
	digest := sha512.Sum512(compressed)
	if "sha512-"+base64.StdEncoding.EncodeToString(digest[:]) != integrity {
		t.Fatal("published middleware digest mismatch")
	}
	registry := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/fixture.tgz" {
			w.Header().Set("Content-Type", "application/octet-stream")
			_, _ = w.Write(compressed)
			return
		}
		if r.URL.Path != "/"+packageName+"/0.1.0" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"name": packageName, "version": "0.1.0", "dist": map[string]string{"tarball": "https://" + r.Host + "/fixture.tgz", "integrity": integrity}})
	}))
	originalClient := http.DefaultClient
	http.DefaultClient = registry.Client()
	t.Cleanup(func() {
		http.DefaultClient = originalClient
		_, _ = plugin.SetRegistry("default")
		registry.Close()
	})
	if _, err := plugin.SetRegistry(registry.URL); err != nil {
		t.Fatal(err)
	}
	pluginRoot := filepath.Join(settings.Dir(), "ios-plugins")
	if err := os.MkdirAll(pluginRoot, 0700); err != nil {
		t.Fatal(err)
	}
	plugin.SetIOSNPMInstaller(func(ctx context.Context, requested string) (string, string, error) {
		if requested != spec {
			return "", "", errors.New("unexpected marketplace spec")
		}
		bundle, err := plugin.DownloadIOSPackage(ctx, requested)
		if err != nil {
			return "", "", err
		}
		if bundle.Name != packageName || bundle.Version != "0.1.0" || bundle.Entry != "param-override.middleware.js" {
			return "", "", errors.New("registry package metadata or middleware entry did not match the published package")
		}
		staging, err := os.MkdirTemp(pluginRoot, ".market-test-")
		if err != nil {
			return "", "", err
		}
		committed := false
		defer func() {
			if !committed {
				_ = os.RemoveAll(staging)
			}
		}()
		if err := plugin.BuildIOSPluginBundle(staging, bundle, "magpie.generated.mjs"); err != nil {
			return "", "", err
		}
		root := filepath.Join(pluginRoot, "bundle-"+plugin.IOSNPMBundleDigest(bundle))
		if err := os.Rename(staging, root); err != nil {
			return "", "", err
		}
		committed = true
		return root, "", nil
	})
	mux := http.NewServeMux()
	pluginRoutes(mux, nil)
	request := func(method, path, body string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, "http://127.0.0.1:12345"+path, strings.NewReader(body))
		req.RemoteAddr = "127.0.0.1:12345"
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, req)
		return rec
	}
	add, err := json.Marshal(map[string]string{"spec": spec})
	if err != nil {
		t.Fatal(err)
	}
	added := request(http.MethodPost, "/api/plugins/add", string(add))
	if added.Code != http.StatusOK {
		t.Fatalf("marketplace add returned %d: %s", added.Code, added.Body.String())
	}
	var state pluginsJSON
	if err := json.Unmarshal(added.Body.Bytes(), &state); err != nil || len(state.Plugins) != 1 || state.Plugins[0].Spec != spec || !state.Plugins[0].IsMiddleware {
		t.Fatalf("real npm package was not registered as middleware: plugins=%+v err=%v body=%s", state.Plugins, err, added.Body.String())
	}
	options := map[string]any{"operations": []map[string]any{{"path": "max_tokens", "mode": "set", "value": float64(32000), "conditions": []map[string]any{{"path": "max_tokens", "mode": "gt", "value": float64(32000)}}}}}
	if err := plugin.SetOptions(packageName, options); err != nil {
		t.Fatalf("configure the published middleware: %v", err)
	}
	middleware.Reload()
	run := middleware.Begin(gwmw.Info{Protocol: "chat", Model: "fixture-model", Path: "/v1/chat/completions"})
	if run == nil {
		t.Fatal("published middleware did not create a request runtime")
	}
	input := []byte(`{"model":"fixture-model","max_tokens":64000,"temperature":0.7}`)
	output, reject := run.Request(input)
	run.End()
	if reject != nil {
		t.Fatalf("published middleware rejected the fixture request: %+v", reject)
	}
	var transformed map[string]any
	if err := json.Unmarshal(output, &transformed); err != nil {
		t.Fatalf("middleware returned invalid JSON: %v", err)
	}
	if transformed["max_tokens"] != float64(32000) || transformed["temperature"] != float64(0.7) {
		t.Fatalf("published middleware transformation = %s", output)
	}
	removeBody, err := json.Marshal(map[string]string{"spec": spec})
	if err != nil {
		t.Fatal(err)
	}
	removed := request(http.MethodPost, "/api/plugins/remove", string(removeBody))
	if removed.Code != http.StatusOK {
		t.Fatalf("marketplace remove returned %d: %s", removed.Code, removed.Body.String())
	}
	middleware.Reload()
	if run := middleware.Begin(gwmw.Info{Protocol: "chat", Model: "fixture-model", Path: "/v1/chat/completions"}); run != nil {
		run.End()
		t.Fatal("middleware runtime remained active after removal")
	}
	if _, ok := plugin.IOSPackageTarget(spec); ok {
		t.Fatal("npm registry still resolves the removed package")
	}
}
