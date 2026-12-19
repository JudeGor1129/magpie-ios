package netproxy

import (
	"context"
	"errors"
	"net"
	"net/http"
	"slices"
	"testing"

	"github.com/yetone/magpie/internal/settings"
)

const iosProxyTarget = "https://192.0.2.12/v1/models"

func iosProxyRequest(t *testing.T, ctx context.Context, target string) *http.Request {
	t.Helper()
	r, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func iosProxySetup(t *testing.T) {
	t.Helper()
	clearProxyEnv(t)
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	t.Setenv("HTTPS_PROXY", "http://127.0.0.1:7890")
	t.Setenv("http_proxy", "http://127.0.0.1:7891")
	t.Setenv("ALL_PROXY", "socks5://127.0.0.1:7892")
}

func TestIOSProxyNoDiscovery(t *testing.T) {
	iosProxySetup(t)
	oldShell, oldDial, oldSystem := shellVar, dialShell, sysCache.p
	t.Cleanup(func() { shellVar, dialShell, sysCache.p = oldShell, oldDial, oldSystem })
	shellVar = func(string) string { t.Error("read login shell"); return "" }
	dialShell = func(string) bool { t.Error("probed a local port"); return false }
	sysCache.p = Proxy{URL: "socks5://127.0.0.1:1080"}
	if System().URL != "" {
		t.Fatal("inherited cached system proxy")
	}
	env := []string{"KEEP=yes", "http_proxy=bad", "HTTPS_PROXY=bad", "ALL_PROXY=bad", "no_proxy=*"}
	for _, global := range []string{"", "direct", "DIRECT"} {
		if err := settings.Save(settings.Settings{Proxy: global, ProxyCustom: "http://127.0.0.1:8000"}); err != nil {
			t.Fatal(err)
		}
		if shown, source := Describe(); shown != "" || source != "off" {
			t.Fatalf("global %q reported %q %q", global, source, shown)
		}
		if got := Env(env); !slices.Equal(got, []string{"KEEP=yes"}) {
			t.Fatalf("global %q retained inherited proxy variables", global)
		}
		for _, target := range []string{iosProxyTarget, "http://192.0.2.12"} {
			req := iosProxyRequest(t, context.Background(), target)
			if p, err := For(req.URL); p != nil || err != nil {
				t.Fatalf("For with %q returned %v, %v", global, p, err)
			}
			if p, configured, err := ForRequest(req); p != nil || configured || err != nil {
				t.Fatalf("ForRequest with %q returned %v, %t, %v", global, p, configured, err)
			}
		}
	}
}

func TestIOSProxyExplicit(t *testing.T) {
	iosProxySetup(t)
	const saved = "socks5://127.0.0.1:1080"
	const global = "https://127.0.0.1:8443"
	s := settings.Settings{Proxy: global, PluginProxy: "@px1", Proxies: []settings.NamedProxy{{ID: "px1", Name: "Selected", URL: saved}}}
	if err := settings.Save(s); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	for _, tc := range []struct{ choice, want string }{
		{"", global}, {" direct ", "direct"}, {"DIRECT", "direct"}, {"@px1", saved},
		{"localhost:8888", "http://localhost:8888"}, {"https://proxy.example", "https://proxy.example"},
		{saved, saved}, {"socks5h://[::1]:1080", "socks5h://[::1]:1080"},
	} {
		req := iosProxyRequest(t, With(ctx, tc.choice), iosProxyTarget)
		if got, err := IOSProxyRoute(req); err != nil || got != tc.want {
			t.Fatalf("choice %q gave %q, %v", tc.choice, got, err)
		}
	}
	if !slices.Contains(EnvDownloads([]string{"ALL_PROXY=bad"}), "HTTPS_PROXY="+saved) {
		t.Fatal("plugin download lost its saved proxy")
	}
	if got, err := IOSProxyRoute(iosProxyRequest(t, Downloads(ctx), iosProxyTarget)); err != nil || got != saved {
		t.Fatalf("download route %q, %v", got, err)
	}
	s.Proxy, s.Proxies[0].User = "@px1", "example"
	if err := settings.Save(s); err != nil {
		t.Fatal(err)
	}
	if shown, source := Describe(); shown != saved || source != "settings" {
		t.Fatal("saved proxy description should omit user information")
	}
	if via, ok, err := ForRequest(iosProxyRequest(t, ctx, iosProxyTarget)); err != nil || !ok || via == nil || via.User.Username() != "example" {
		t.Fatal("global saved proxy lost its login")
	}
	s.Proxy = ""
	if err := settings.Save(s); err != nil {
		t.Fatal(err)
	}
	if via, ok, err := ForRequest(iosProxyRequest(t, ctx, iosProxyTarget)); err != nil || ok || via != nil {
		t.Fatal("saved proxy selected without an active choice")
	}
	for _, target := range []string{"http://127.0.0.1:3425", "http://[::1]:3425", "http://LOCALHOST.:3425"} {
		req := iosProxyRequest(t, With(ctx, "@px1"), target)
		if p, err := Func(req); p != nil || err != nil {
			t.Fatalf("loopback %q used %v, %v", target, p, err)
		}
	}
}

func TestIOSProxyDispatchFailure(t *testing.T) {
	iosProxySetup(t)
	oldTransport, oldClient := http.DefaultTransport, http.DefaultClient
	t.Cleanup(func() { http.DefaultTransport, http.DefaultClient = oldTransport, oldClient })
	var attempts []string
	http.DefaultTransport = &http.Transport{DialContext: func(_ context.Context, _, addr string) (net.Conn, error) {
		attempts = append(attempts, addr)
		return nil, errors.New("simulated connection failure")
	}}
	http.DefaultClient = &http.Client{}
	Install()
	ctx := context.Background()
	check := func(c context.Context, want ...string) {
		t.Helper()
		attempts = nil
		if res, err := http.DefaultClient.Do(iosProxyRequest(t, c, iosProxyTarget)); err == nil {
			res.Body.Close()
			t.Fatal("unexpected successful request")
		}
		if !slices.Equal(attempts, want) {
			t.Fatalf("dialed %v, want %v", attempts, want)
		}
	}
	const dest = "192.0.2.12:443"
	check(ctx, dest)
	if err := settings.Save(settings.Settings{Proxy: "http://127.0.0.1:8800"}); err != nil {
		t.Fatal(err)
	}
	check(ctx, "127.0.0.1:8800")
	check(With(ctx, "direct"), dest)
	check(With(ctx, "https://127.0.0.1:8443"), "127.0.0.1:8443")
	check(With(ctx, "socks5://127.0.0.1:1080"), "127.0.0.1:1080")
	check(Hold(With(ctx, "direct"), errors.New("held")))
	for _, bad := range []string{"@missing", "http://", "socks5://:1080", "ftp://localhost", "http://localhost:99999"} {
		check(With(ctx, bad))
		if !slices.Contains(EnvWith(bad, []string{"HTTP_PROXY=old"}), "HTTP_PROXY="+DeadProxy) {
			t.Fatal("invalid proxy did not fail closed in child environment")
		}
	}
	if err := settings.Save(settings.Settings{Proxy: "direct"}); err != nil {
		t.Fatal(err)
	}
	check(ctx, dest)
}
