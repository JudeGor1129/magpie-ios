package main

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/yetone/magpie/internal/access"
	"github.com/yetone/magpie/internal/gateway"
	"github.com/yetone/magpie/internal/settings"
)

func TestValidateLANHostRequiresPrivateAssignedIPv4AndSafePort(t *testing.T) {
	ips := localIPv4Addresses()
	if len(ips) > 0 {
		if err := validateLANHost(ips[0], 1024); err != nil {
			t.Fatalf("assigned private IPv4 rejected: %v", err)
		}
	}
	for _, tc := range []struct {
		host string
		port int
	}{
		{"127.0.0.1", 3425}, {"0.0.0.0", 3425}, {"169.254.1.2", 3425}, {"8.8.8.8", 3425}, {"::1", 3425}, {"192.168.255.254", 3425}, {"192.168.1.1", 1023}, {"192.168.1.1", 65536},
	} {
		if err := validateLANHost(tc.host, tc.port); err == nil {
			t.Errorf("validateLANHost(%q,%d) accepted unsafe/unassigned input", tc.host, tc.port)
		}
	}
}

func TestLocalGatewayConfigPersistsOnlyNonSecretFields(t *testing.T) {
	oldRoot := runtimeRoot
	runtimeRoot = t.TempDir()
	t.Cleanup(func() { runtimeRoot = oldRoot })
	want := localGatewayConfig{Host: "192.168.1.20", Port: 4242, KeyID: "test-id"}
	if err := persistGatewayConfig(want); err != nil {
		t.Fatal(err)
	}
	got := loadGatewayConfig()
	if got != want {
		t.Fatalf("restored %#v, want %#v", got, want)
	}
	b, err := os.ReadFile(filepath.Join(runtimeRoot, "local-gateway.json"))
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	if err = json.Unmarshal(b, &fields); err != nil {
		t.Fatal(err)
	}
	if len(fields) != 3 || fields["host"] != want.Host || fields["port"] != float64(want.Port) || fields["keyID"] != want.KeyID {
		t.Fatalf("unexpected persisted settings fields: %#v", fields)
	}
	info, err := os.Stat(filepath.Join(runtimeRoot, "local-gateway.json"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0600 {
		t.Fatalf("config mode %o, want 0600", info.Mode().Perm())
	}
}

func TestGatewayShareUsesTLSAndRotatesNamedKey(t *testing.T) {
	root := t.TempDir()
	t.Setenv("HOME", filepath.Join(root, "home"))
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(root, "config"))
	t.Setenv("XDG_DATA_HOME", filepath.Join(root, "data"))
	t.Setenv("MAGPIE_ADDR", "127.0.0.1:3425")
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	oldRoot, oldConfig := runtimeRoot, savedGateway
	runtimeRoot, savedGateway = root, localGatewayConfig{Port: 3425}
	t.Cleanup(func() { runtimeRoot, savedGateway = oldRoot, oldConfig })
	if err := settings.Save(settings.Settings{}); err != nil {
		t.Fatal(err)
	}
	if err := prepareKey(false); err != nil {
		t.Fatal(err)
	}
	oldSecret, err := access.Update("copy-key", access.Change{Key: savedGateway.KeyID})
	if err != nil || oldSecret == "" {
		t.Fatal("named gateway key could not be read")
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	share, err := newShare(ln, "127.0.0.1", gateway.New())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = share.socket.Close(); _ = share.server.Close() })
	go share.serve()
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM([]byte(share.ca)) || len(strings.Split(share.fingerprint, ":")) != 32 {
		t.Fatal("missing CA certificate or SHA-256 fingerprint")
	}
	transport := &http.Transport{TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS12}}
	t.Cleanup(transport.CloseIdleConnections)
	client := &http.Client{Transport: transport, Timeout: 10 * time.Second}
	check := func(scheme string, path string, secret string, want int) {
		t.Helper()
		req, err := http.NewRequest(http.MethodGet, scheme+"://"+ln.Addr().String()+path, nil)
		if err != nil {
			t.Fatal(err)
		}
		if secret != "" {
			req.Header.Set("Authorization", "Bearer "+secret)
		}
		response, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = response.Body.Close()
		if response.StatusCode != want {
			t.Fatalf("%s %s: %d, want %d", scheme, path, response.StatusCode, want)
		}
	}
	check("https", "/v1/models", "", http.StatusUnauthorized)
	check("https", "/v1/models", "fixture-invalid", http.StatusUnauthorized)
	check("https", "/v1/models", oldSecret, http.StatusOK)
	check("https", "/api/signin", oldSecret, http.StatusNotFound)
	check("http", "/v1/models", "", http.StatusBadRequest)
	if err := prepareKey(true); err != nil {
		t.Fatal(err)
	}
	newSecret, err := access.Update("copy-key", access.Change{Key: savedGateway.KeyID})
	if err != nil || newSecret == "" || newSecret == oldSecret {
		t.Fatal("gateway key did not rotate")
	}
	check("https", "/v1/models", oldSecret, http.StatusUnauthorized)
	check("https", "/v1/models", newSecret, http.StatusOK)
}
