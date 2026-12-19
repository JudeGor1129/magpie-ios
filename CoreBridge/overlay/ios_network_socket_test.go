package gateway

import (
	"context"
	"errors"
	"net/http"
	"testing"

	"github.com/yetone/magpie/internal/netproxy"
	"github.com/yetone/magpie/internal/settings"
)

func TestIOSProxySocketIsolation(t *testing.T) {
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	ctx := context.Background()
	key := func(c context.Context) string {
		t.Helper()
		r, err := http.NewRequestWithContext(c, http.MethodGet, "https://192.0.2.12/v1/responses", nil)
		if err != nil {
			t.Fatal(err)
		}
		return codexKeepKeyOf(r, "same-session", "")
	}
	direct := key(netproxy.With(ctx, "direct"))
	if direct == "" || key(ctx) != direct {
		t.Fatal("empty global choice should use the direct pool")
	}
	const proxy = "socks5://127.0.0.1:1080"
	if err := settings.Save(settings.Settings{Proxy: proxy}); err != nil {
		t.Fatal(err)
	}
	via := key(ctx)
	if via == "" || via == direct || via != key(netproxy.With(ctx, proxy)) || direct != key(netproxy.With(ctx, "direct")) {
		t.Fatal("socket reuse did not follow the effective route")
	}
	if key(netproxy.With(ctx, "@missing")) != "" || key(netproxy.Hold(ctx, errors.New("held"))) != "" {
		t.Fatal("a failed proxy choice or held request could reuse a socket")
	}
}
