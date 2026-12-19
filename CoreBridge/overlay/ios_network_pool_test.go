package netproxy

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/yetone/magpie/internal/settings"
)

func TestIOSProxyAccountReuse(t *testing.T) {
	iosProxySetup(t)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, r.RemoteAddr) }))
	defer server.Close()
	d := Dispatch(&http.Transport{Proxy: Func}).(*dispatch)
	defer d.CloseIdleConnections()
	get := func(account string) string {
		t.Helper()
		ctx := IOSWithOwner(With(context.Background(), server.URL), "sample", account)
		req := iosProxyRequest(t, ctx, "http://192.0.2.12/status")
		res, err := d.RoundTrip(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		b, err := io.ReadAll(res.Body)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	first := get("one")
	if first == "" || get("two") == first || get("one") != first {
		t.Fatal("account transport isolation or reuse failed")
	}
	for i := 0; i < 35; i++ {
		get(strconv.Itoa(i))
		if get("one") != first {
			t.Fatal("active connection evicted")
		}
	}
	if len(d.own) != 32 || len(d.recency.used) != 32 {
		t.Fatal("unbounded transport cache")
	}
}

func TestIOSProxyHandshakeChange(t *testing.T) {
	iosProxySetup(t)
	var h IOSHandshake
	ctx := h.Observe(With(context.Background(), "socks5://127.0.0.1:1080"))
	req := iosProxyRequest(t, ctx, iosProxyTarget)
	iosHandshakeSent(ctx, "direct")
	if h.Matches(req) {
		t.Fatal("mismatched route accepted")
	}
	iosHandshakeSent(ctx, "socks5://127.0.0.1:1080")
	if !h.Matches(req) {
		t.Fatal("identical route not reused")
	}
	a := req.Clone(IOSWithOwner(ctx, "p", "a"))
	b := req.Clone(IOSWithOwner(ctx, "p", "b"))
	if IOSSocketScope(a) == IOSSocketScope(b) {
		t.Fatal("different owners share a scope")
	}
}

func TestIOSProxyHealthRevision(t *testing.T) {
	iosProxySetup(t)
	resetGroups()
	defer resetGroups()
	old := groupDial
	defer func() { groupDial = old }()
	node := settings.NamedProxy{ID: "n", URL: "http://127.0.0.1:9000"}
	var hold atomic.Bool
	started, release := make(chan struct{}), make(chan struct{})
	groupDial = func(ctx context.Context, network, address string) (net.Conn, error) {
		if hold.Load() {
			close(started)
			select {
			case <-release:
			case <-ctx.Done():
			}
		}
		return nil, errors.New("offline")
	}
	run := func() { probeMembers([]settings.NamedProxy{node}) }
	run()
	h := healthOf(iosMemberKey(node))
	if h.fails != 0 {
		t.Fatal("one probe moved a healthy proxy")
	}
	hold.Store(true)
	done := make(chan struct{})
	go func() { defer close(done); run() }()
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		close(release)
		<-done
		t.Fatal("no probe")
	}
	memberWorked(settings.NamedProxy{ID: "g"}, node)
	close(release)
	<-done
	if h.iosMisses != 0 || h.fails != 0 {
		t.Fatal("old failure overwrote a successful request")
	}
	hold.Store(false)
	run()
	run()
	if h.fails != 1 {
		t.Fatal("no backoff")
	}
	node.URL = "http://127.0.0.1:9001"
	if healthOf(iosMemberKey(node)).fails != 0 {
		t.Fatal("changed proxy inherited old failure")
	}
}

func TestIOSProxyProbeLimit(t *testing.T) {
	iosProxySetup(t)
	resetGroups()
	defer resetGroups()
	old := groupDial
	defer func() { groupDial = old }()
	var running, peak, count atomic.Int32
	groupDial = func(ctx context.Context, network, address string) (net.Conn, error) {
		count.Add(1)
		n := running.Add(1)
		defer running.Add(-1)
		for top := peak.Load(); n > top; top = peak.Load() {
			if peak.CompareAndSwap(top, n) {
				break
			}
		}
		select {
		case <-ctx.Done():
		case <-time.After(time.Millisecond):
		}
		return nil, errors.New("offline")
	}
	var wg sync.WaitGroup
	for i := 0; i < 3; i++ {
		var members []settings.NamedProxy
		for j := 0; j < 9; j++ {
			members = append(members, settings.NamedProxy{ID: strconv.Itoa(i*10 + j), URL: "http://127.0.0.1:9000"})
		}
		wg.Add(1)
		go func() { defer wg.Done(); probeMembers(members) }()
	}
	wg.Wait()
	if count.Load() != 27 || peak.Load() > 4 || len(iosProbeSlots) != 0 {
		t.Fatal("probe limit or cleanup failure")
	}
}

func TestIOSProxyLatencyExpiry(t *testing.T) {
	iosProxySetup(t)
	resetGroups()
	defer resetGroups()
	g := settings.NamedProxy{ID: "g", Mode: settings.ProxyLowestLatency}
	first := settings.NamedProxy{ID: "one", URL: "http://127.0.0.1:9000"}
	second := settings.NamedProxy{ID: "two", URL: "http://127.0.0.1:9001"}
	ms := []settings.NamedProxy{first, second}
	now := groupNow()
	a, b := healthOf(iosMemberKey(first)), healthOf(iosMemberKey(second))
	a.latency, a.measured = time.Millisecond, now.Add(-3*GroupProbeEvery)
	b.latency, b.measured = 60*time.Millisecond, now
	if IOSLastProbe(first) != nil || groupOrder(g, ms)[0].ID != second.ID {
		t.Fatal("expired latency affected selection")
	}
	a.measured = now
	a.iosMisses = 2
	if groupOrder(g, ms)[0].ID != second.ID {
		t.Fatal("unreachable member kept old preference")
	}
	memberWorked(g, first)
	status := IOSLastProbe(first)
	if status == nil || status.Latency != 1 || groupOrder(g, ms)[0].ID != first.ID {
		t.Fatal("successful member was not restored")
	}
}
