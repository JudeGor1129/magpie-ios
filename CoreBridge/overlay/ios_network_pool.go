package netproxy

import (
	"context"
	"crypto/sha256"
	"encoding/binary"
	"net/http"
	"sync"
	"time"

	"github.com/yetone/magpie/internal/settings"
)

type iosOwnerKey struct{}
type iosOwner [32]byte

func iosPoolDigest(values ...string) iosOwner {
	h := sha256.New()
	var length [8]byte
	for _, v := range values {
		binary.LittleEndian.PutUint64(length[:], uint64(len(v)))
		h.Write(length[:])
		h.Write([]byte(v))
	}
	var owner iosOwner
	h.Sum(owner[:0])
	return owner
}

func IOSWithOwner(ctx context.Context, provider, account string) context.Context {
	if !iosProxyPolicy() || provider == "" {
		return ctx
	}
	return context.WithValue(ctx, iosOwnerKey{}, iosPoolDigest(provider, account))
}

func iosRequestPool(req *http.Request) iosOwner {
	if !iosProxyPolicy() {
		return iosOwner{}
	}
	id, _ := req.Context().Value(iosOwnerKey{}).(iosOwner)
	var values []string
	for _, name := range []string{"Authorization", "Chatgpt-Account-Id", "Api-Key", "X-Api-Key", "X-Goog-Api-Key", "Copilot-Session-Token", "Cookie"} {
		for _, v := range req.Header.Values(name) {
			if v != "" {
				values = append(values, name, v)
			}
		}
	}
	if len(values) == 0 {
		return id
	}
	return iosPoolDigest(append(values, string(id[:]))...)
}

func IOSSocketScope(req *http.Request) string {
	if !iosProxyPolicy() {
		return ""
	}
	key := iosRequestPool(req)
	return string(key[:])
}

type iosRecency struct {
	ticks uint64
	used  map[route]uint64
}

func (c *iosRecency) touch(r route) {
	if c.used == nil {
		c.used = make(map[route]uint64)
	}
	c.ticks++
	c.used[r] = c.ticks
}

func (d *dispatch) iosEvict() {
	var oldest route
	var tick uint64
	for key := range d.own {
		at := d.recency.used[key]
		if tick == 0 || at < tick {
			oldest, tick = key, at
		}
	}
	if tr := d.own[oldest]; tr != nil {
		delete(d.own, oldest)
		delete(d.recency.used, oldest)
		tr.CloseIdleConnections()
		calmed.Delete(tr)
	}
}

func iosMemberKey(m settings.NamedProxy) string {
	if !iosProxyPolicy() {
		return m.ID
	}
	hash := iosPoolDigest(m.ID, m.URL, m.User, m.Pass, m.HostKey, m.Key)
	return string(hash[:])
}

var iosProbeSlots = make(chan struct{}, 4)
var iosProbePending sync.Map

func iosProbeMembers(ms []settings.NamedProxy) {
	var wg sync.WaitGroup
	for _, m := range ms {
		addr := memberAddr(m)
		if addr == "" {
			continue
		}
		key := iosMemberKey(m)
		if _, dup := iosProbePending.LoadOrStore(key, true); dup {
			continue
		}
		iosProbeSlots <- struct{}{}
		groupState.Lock()
		h := healthOf(key)
		generation := h.iosGeneration
		groupState.Unlock()
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer iosProbePending.Delete(key)
			defer func() { <-iosProbeSlots }()
			ctx, cancel := context.WithTimeout(context.Background(), groupProbeWait)
			defer cancel()
			start := time.Now()
			conn, err := groupDial(ctx, "tcp", addr)
			took := max(time.Since(start), time.Microsecond)
			if conn != nil {
				_ = conn.Close()
			}
			groupState.Lock()
			defer groupState.Unlock()
			if groupState.member[key] != h || generation != h.iosGeneration {
				return
			}
			if err != nil {
				h.iosMisses++
				if h.iosMisses >= 2 {
					iosRecordFailure(h)
				}
				return
			}
			now := groupNow()
			if previous := iosRecentLatency(h, now); previous > 0 {
				took = (3*previous + took) / 4
			}
			h.iosMisses = 0
			h.latency, h.measured = took, now
		}()
	}
	wg.Wait()
}

type iosHandshakeKey struct{}

type IOSHandshake struct {
	mu     sync.Mutex
	actual iosOwner
}

func (h *IOSHandshake) Observe(ctx context.Context) context.Context {
	if !iosProxyPolicy() {
		return ctx
	}
	return context.WithValue(ctx, iosHandshakeKey{}, h)
}

func iosHandshakeSent(ctx context.Context, choice string) {
	if h, ok := ctx.Value(iosHandshakeKey{}).(*IOSHandshake); ok {
		h.mu.Lock()
		h.actual = iosPoolDigest(choice)
		h.mu.Unlock()
	}
}

func (h *IOSHandshake) Matches(req *http.Request) bool {
	if !iosProxyPolicy() {
		return true
	}
	choice, err := IOSProxyRoute(req)
	if err != nil {
		return false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.actual == iosPoolDigest(choice)
}

type IOSProbeStatus struct {
	Latency int64 `json:"ms,omitempty"`
	RetryAt int64 `json:"retryAt,omitempty"`
}

func IOSLastProbe(m settings.NamedProxy) *IOSProbeStatus {
	if m.IsGroup() || !iosProxyPolicy() {
		return nil
	}
	key := iosMemberKey(m)
	groupState.Lock()
	defer groupState.Unlock()
	h := groupState.member[key]
	if h == nil {
		return nil
	}
	now := groupNow()
	if h.downUntil.After(now) {
		return &IOSProbeStatus{RetryAt: h.downUntil.UnixMilli()}
	}
	latency := iosRecentLatency(h, now)
	if latency <= 0 || h.iosMisses != 0 {
		return nil
	}
	return &IOSProbeStatus{Latency: max(1, latency.Milliseconds())}
}

func iosRecentLatency(h *memberHealth, now time.Time) time.Duration {
	if iosProxyPolicy() && (h.iosMisses >= 2 || now.Before(h.measured) || now.Sub(h.measured) > 2*GroupProbeEvery) {
		return 0
	}
	return h.latency
}
