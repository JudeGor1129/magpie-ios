package gui

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/yetone/magpie/internal/plugin"
	"github.com/yetone/magpie/internal/settings"
)

func TestMobileMarketPageLifecycle(t *testing.T) {
	home := t.TempDir()
	for _, key := range []string{"HOME", "USERPROFILE", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"} {
		t.Setenv(key, home)
	}
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	t.Setenv("MAGPIE_PLUGIN_MARKET", "off")
	t.Setenv("MAGPIE_BUN", filepath.Join(home, "missing"))
	if _, err := plugin.LoadNow(); err != nil {
		t.Fatal(err)
	}
	const name = "@fixture/mobile-page"
	const spec = name + "@latest"
	root := filepath.Join(settings.Dir(), "ios-plugins", "bundle-"+strings.Repeat("d", 64))
	data := []byte(`{"name":"@fixture/mobile-page","version":"1.0.0","magpie":{"page":{"title":"Fixture","file":"page/index.html","icon":"page/logo.svg"},"panels":[{"slot":"usage","file":"page/index.html"}],"actions":[{"id":"check","menu":"provider"}],"permissions":["usage:summary"]}}`)
	var m map[string]json.RawMessage
	if err := json.Unmarshal(data, &m); err != nil {
		t.Fatal(err)
	}
	files := map[string][]byte{"package.json": data, "page/index.html": []byte(`<script src="_magpie/bridge.js"></script>`), "page/logo.svg": []byte(`<svg/>`), "bundle.js": []byte(`throw Error("not a provider")`)}
	plugin.SetIOSNPMInstaller(func(ctx context.Context, s string) (string, string, error) {
		if err := os.MkdirAll(root, 0700); err != nil {
			return "", "", err
		}
		return root, "", plugin.BuildIOSPluginBundle(root, plugin.IOSPackageBundle{Name: name, Version: "1.0.0", Manifest: m, ManifestData: data, Files: files, Entry: "page/index.html"}, "magpie.generated.cjs")
	})
	t.Cleanup(func() { plugin.SetIOSNPMInstaller(nil); plugin.Settle() })
	mux := http.NewServeMux()
	pluginRoutes(mux, nil)
	pluginPageRoutes(mux, true)
	request := func(url, body string, status int) string {
		t.Helper()
		method := "GET"
		if body != "" {
			method = "POST"
		}
		req := httptest.NewRequest(method, "http://127.0.0.1:12345"+url, strings.NewReader(body))
		req.RemoteAddr = "127.0.0.1:12345"
		w := httptest.NewRecorder()
		mux.ServeHTTP(w, req)
		if w.Code != status {
			t.Fatalf("%s: %d %s", url, w.Code, w.Body.String())
		}
		return w.Body.String()
	}
	request("/api/plugins/add", `{"spec":"`+name+`"}`, 200)
	var pages []pluginPage
	if err := json.Unmarshal([]byte(request("/api/plugin-pages", "", 200)), &pages); err != nil || len(pages) != 1 || pages[0].Spec != spec || len(pages[0].Actions) != 1 || plugin.HasMobileBundle() {
		t.Fatalf("page registration failed: %+v %v", pages, err)
	}
	p := pages[0]
	var snapshot struct {
		Version    int
		Pages      []pluginPage
		Panels     []pluginPanel
		Incomplete bool
	}
	fetch := func() {
		t.Helper()
		data := request("/api/plugin-pages?catalog=1", "", 200)
		if err := json.Unmarshal([]byte(data), &snapshot); err != nil || snapshot.Version != 1 || snapshot.Incomplete || snapshot.Pages == nil || snapshot.Panels == nil {
			t.Fatal("invalid combined catalog")
		}
	}
	fetch()
	if len(snapshot.Pages) != 1 || len(snapshot.Panels) != 1 || snapshot.Pages[0].URL != p.URL || snapshot.Panels[0].Spec != p.Spec {
		t.Fatal("catalog mismatch")
	}
	if err := plugin.SetOff(name, true); err != nil {
		t.Fatal(err)
	}
	fetch()
	if len(snapshot.Pages) != 0 || len(snapshot.Panels) != 0 {
		t.Fatal("disabled plugin advertised")
	}
	request(p.URL, "", 404)
	if err := plugin.SetOff(name, false); err != nil {
		t.Fatal(err)
	}
	state, err := os.ReadFile(plugin.ListPath())
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(plugin.ListPath(), []byte(`{"plugins":`), 0600); err != nil {
		t.Fatal(err)
	}
	request("/api/plugin-pages?catalog=1", "", 503)
	request(p.URL, "", 404)
	if err = os.WriteFile(plugin.ListPath(), state, 0600); err != nil {
		t.Fatal(err)
	}
	fetch()
	if len(snapshot.Pages) != 1 || len(snapshot.Panels) != 1 {
		t.Fatal("catalog not recovered")
	}
	request(p.URL, "", 200)
	request(p.Icon, "", 200)
	request(strings.TrimSuffix(p.URL, "index.html")+pluginBridgePath, "", 200)
	if !strings.Contains(request("/api/plugin-panels", "", 200), "usage") {
		t.Fatal("panel missing")
	}
	request("/api/plugin-pages/read", `{"spec":"`+spec+`","read":"providers:list"}`, 403)
	request("/api/plugin-pages/options", `{"spec":"`+spec+`","options":{"theme":"dark"}}`, 200)
	if plugin.Load().Plugins[0].Options["theme"] != "dark" {
		t.Fatal("option not saved")
	}
	request("/api/plugins/remove", `{"spec":"`+spec+`"}`, 200)
	request(p.URL, "", 404)
	if _, ok := plugin.IOSPackageTarget(spec); ok {
		t.Fatal("mapping survived removal")
	}
	if _, err := os.Stat(root); !os.IsNotExist(err) {
		t.Fatal("bundle survived removal")
	}
}

func mobilePageFixture(t *testing.T, source string) (http.Handler, string) {
	t.Helper()
	home := t.TempDir()
	for _, key := range []string{"HOME", "USERPROFILE", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"} {
		t.Setenv(key, home)
	}
	root := filepath.Join(settings.Dir(), "ios-plugins", "bundle-"+strings.Repeat("a", 64))
	manifest := []byte(`{"name":"fixture-ui","version":"1.0.0","main":"dist/service.js","magpie":{"page":{"file":"page/index.html","service":{"port":3555,"option":"uiPort"}},"actions":[{"id":"inspect","menu":"provider"}]}}`)
	var m map[string]json.RawMessage
	if err := json.Unmarshal(manifest, &m); err != nil {
		t.Fatal(err)
	}
	files := map[string][]byte{
		"package.json": manifest, "dist/service.js": []byte(source),
		"page/index.html":    []byte(`<script src="_magpie/bridge.js"></script>`),
		"dist/ui/index.html": []byte(`<!doctype html><html><head><script src="./app.js"></script></head></html>`),
		"dist/ui/app.js":     []byte(`window.appLoaded=true`),
	}
	b := plugin.IOSPackageBundle{Name: "fixture-ui", Version: "1.0.0", Manifest: m, ManifestData: manifest, Files: files, Entry: "page/index.html"}
	if err := plugin.BuildIOSPluginBundle(root, b, "mobile.cjs"); err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(plugin.List{Plugins: []plugin.Entry{{Spec: root, Options: map[string]any{"uiPort": 4567}}}})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(settings.Dir(), "plugins.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := plugin.LoadNow(); err != nil {
		t.Fatal(err)
	}
	h := serviceMux(true)
	p := listed(t, h)
	if p.Service != pageServicePath || len(p.Actions) != 1 || p.Actions[0].ID != "inspect" {
		t.Fatal("missing page service or action")
	}
	return h, strings.TrimSuffix(p.URL, "index.html") + p.Service
}

func mobilePageResponse(t *testing.T, h http.Handler, path, origin string, status int) *httptest.ResponseRecorder {
	t.Helper()
	r := httptest.NewRequest("GET", "http://127.0.0.1:12345"+path, nil)
	r.RemoteAddr = "127.0.0.1:50000"
	r.Header.Set("Origin", origin)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != status {
		t.Fatalf("%s: got %d, want %d", path, w.Code, status)
	}
	return w
}

func TestMobileMarketPageServiceUI(t *testing.T) {
	h, base := mobilePageFixture(t, `export default function() {}`)
	for _, path := range []string{"", "index.html", "ui?lang=zh"} {
		w := mobilePageResponse(t, h, base+path, "", 200)
		if !strings.Contains(w.Body.String(), `<script src="./_runtime.js"></script><script src="./app.js">`) || !strings.Contains(w.Header().Get("Content-Security-Policy"), "sandbox allow-scripts;") {
			t.Fatal("missing early runtime or sandbox")
		}
	}
	mobilePageResponse(t, h, base+"app.js", "null", 200)
	mobilePageResponse(t, h, base+"_gateway/v1/models", "null", 404)
	mobilePageResponse(t, h, base+"_runtime.js", "https://example.invalid", 403)
	mobilePageResponse(t, h, "/api/plugin-pages", "null", 403)
}

func TestMobileMarketPageRequestDispatch(t *testing.T) {
	const service = `function serve(ctx, options) {
  Bun.serve({port: options.port, async fetch(req) {
    const u = new URL(req.url)
    if (u.pathname === '/api/nested') return fetch(new Request(u.origin+'/api/echo?n=2', {method:'POST',body:'inner'}))
    return new Response([u.port,u.pathname,u.search,req.method,req.headers.get('X-Note'),await req.text()].join('|'))
  }})
}`
	for name, entry := range map[string]string{
		"sync":  `export default serve`,
		"named": `export {serve as FixtureUI}`,
		"async": `export default {async server(ctx, options){await Promise.resolve();serve(ctx, options)}}`,
	} {
		t.Run(name, func(t *testing.T) {
			h, base := mobilePageFixture(t, service+"\n"+entry)
			runtime := mobilePageResponse(t, h, base+"_runtime.js", "null", 200).Body.String()
			const setup = `
const assert = require('node:assert/strict')
const crypto = require('node:crypto').webcrypto
const location = new URL('http://127.0.0.1:12345/page/_magpie/service/ui?lang=zh')
const window = {fetch:async input=>new Response('asset:'+input)}
const document = {createElement:()=>({}), documentElement:{append:el=>assert.fail(el.textContent)}}
;`
			const checks = `
;(async()=>{
 const req=new Request(new URL('api/echo?n=1',location), {method:'POST',headers:{'X-Note':'a'},body:'hello'})
 assert.equal(await (await window.fetch(req)).text(),'4567|/api/echo|?n=1|POST|a|hello')
 assert.equal(await (await window.fetch('/api/nested')).text(),'4567|/api/echo|?n=2|POST||inner')
 assert.equal(await (await window.fetch('app.js')).text(),'asset:app.js')
 assert.equal(await (await window.fetch('https://example.invalid/api/echo')).text(),'asset:https://example.invalid/api/echo')
 console.log('done')
})().catch(e=>{console.error(e);process.exitCode=1})`
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, "node", "--input-type=commonjs", "-")
			cmd.Stdin = strings.NewReader(setup + runtime + checks)
			if output, err := cmd.CombinedOutput(); err != nil || strings.TrimSpace(string(output)) != "done" {
				t.Fatalf("page dispatch: %v %s", err, output)
			}
		})
	}
}
