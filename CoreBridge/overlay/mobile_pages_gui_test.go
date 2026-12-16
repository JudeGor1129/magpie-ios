package gui

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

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
