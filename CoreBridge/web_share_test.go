package main

import (
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
)

func TestWebShareAddressDiscoveryFiltersToPrivateLANInterfaces(t *testing.T) {
	interfaces := []net.Interface{
		{Name: "en0", Flags: net.FlagUp},
		{Name: "bridge100", Flags: net.FlagUp},
		{Name: "utun4", Flags: net.FlagUp},
		{Name: "pdp_ip0", Flags: net.FlagUp},
		{Name: "awdl0", Flags: net.FlagUp},
		{Name: "en1", Flags: net.FlagUp | net.FlagLoopback},
		{Name: "en2", Flags: net.FlagUp},
		{Name: "en3", Flags: 0},
	}
	fixtures := map[string][]net.Addr{
		"en0":       {&net.IPNet{IP: net.ParseIP("192.168.1.4"), Mask: net.CIDRMask(24, 32)}, &net.IPNet{IP: net.ParseIP("8.8.8.8"), Mask: net.CIDRMask(24, 32)}},
		"bridge100": {&net.IPAddr{IP: net.ParseIP("172.20.10.1")}},
		"utun4":     {&net.IPAddr{IP: net.ParseIP("10.9.0.1")}},
		"pdp_ip0":   {&net.IPAddr{IP: net.ParseIP("10.8.0.1")}},
		"awdl0":     {&net.IPAddr{IP: net.ParseIP("169.254.8.2")}},
		"en1":       {&net.IPAddr{IP: net.ParseIP("192.168.3.2")}},
		"en2":       {&net.IPAddr{IP: net.ParseIP("100.64.0.2")}},
		"en3":       {&net.IPAddr{IP: net.ParseIP("192.168.4.2")}},
	}
	got := webIPv4AddressesFrom(interfaces, func(iface net.Interface) ([]net.Addr, error) {
		return fixtures[iface.Name], nil
	})
	want := []string{"172.20.10.1", "192.168.1.4"}
	if !sameWebShareAddresses(got, want) {
		t.Fatalf("webIPv4AddressesFrom() = %v, want %v", got, want)
	}
	if err := validateWebShareHost("172.20.10.1", 3426, got); err != nil {
		t.Fatalf("hotspot bridge address rejected: %v", err)
	}
	for _, host := range []string{"10.9.0.1", "8.8.8.8", "169.254.8.2", "192.168.4.2", "127.0.0.1", "0.0.0.0"} {
		if err := validateWebShareHost(host, 3426, got); err == nil {
			t.Errorf("unsafe or unavailable address %q accepted", host)
		}
	}
	if err := validateWebShareHost("192.168.1.4", 1023, got); err == nil {
		t.Fatal("privileged port accepted")
	}
}

func TestWebShareBusyCountsActiveWorkButNotLongLivedIdleRequests(t *testing.T) {
	before := webShareBusyCount.Load()
	handler := webShareBusyHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		want := before
		if webShareRequestBusy(r) {
			want++
		}
		if got := webShareBusyCount.Load(); got != want {
			t.Errorf("in-flight count for %s %s = %d, want %d", r.Method, r.URL.Path, got, want)
		}
	}))
	for _, tc := range []struct {
		method string
		path   string
		header string
		busy   bool
	}{
		{http.MethodPost, "/api/settings", "", true},
		{http.MethodGet, "/api/state", "", true},
		{http.MethodGet, "/api/events", "", false},
		{http.MethodGet, "/api/dev/wait", "", false},
		{http.MethodGet, "/api/work", "text/event-stream", false},
		{http.MethodGet, "/", "", true},
		{http.MethodHead, "/", "", false},
		{http.MethodOptions, "/api/state", "", false},
	} {
		recorder := httptest.NewRecorder()
		request := httptest.NewRequest(tc.method, tc.path, nil)
		if tc.header != "" {
			request.Header.Set("Accept", tc.header)
		}
		if got := webShareRequestBusy(request); got != tc.busy {
			t.Errorf("webShareRequestBusy(%s %s) = %t, want %t", tc.method, tc.path, got, tc.busy)
		}
		handler.ServeHTTP(recorder, request)
		if got := webShareBusyCount.Load(); got != before {
			t.Fatalf("in-flight count leaked after %s %s: %d", tc.method, tc.path, got)
		}
	}
}

func TestWebShareConfigPersistsOnlyAddressAndPort(t *testing.T) {
	oldRoot, oldConfig := runtimeRoot, savedWebShare
	runtimeRoot = t.TempDir()
	savedWebShare = webShareConfig{Host: "192.168.1.20", Port: 4321}
	t.Cleanup(func() { runtimeRoot, savedWebShare = oldRoot, oldConfig })
	if err := persistWebShareConfig(savedWebShare); err != nil {
		t.Fatal(err)
	}
	got := loadWebShareConfig()
	if got != savedWebShare {
		t.Fatalf("restored %#v, want %#v", got, savedWebShare)
	}
	data, err := os.ReadFile(webShareConfigPath())
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	if err = json.Unmarshal(data, &fields); err != nil {
		t.Fatal(err)
	}
	if len(fields) != 2 || fields["host"] != savedWebShare.Host || fields["port"] != float64(savedWebShare.Port) {
		t.Fatalf("unexpected saved web sharing fields: %#v", fields)
	}
	info, err := os.Stat(webShareConfigPath())
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0600 {
		t.Fatalf("settings mode %o, want 0600", info.Mode().Perm())
	}
}
