package gui

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/yetone/magpie/internal/gateway"
)

func TestIOSWebShareHandlerAllowsAuthenticatedLANPeerWithoutClientCertificate(t *testing.T) {
	root := t.TempDir()
	for name, value := range map[string]string{
		"HOME":            filepath.Join(root, "home"),
		"XDG_CONFIG_HOME": filepath.Join(root, "config"),
		"XDG_CACHE_HOME":  filepath.Join(root, "cache"),
		"XDG_DATA_HOME":   filepath.Join(root, "data"),
		"XDG_STATE_HOME":  filepath.Join(root, "state"),
	} {
		if err := os.MkdirAll(value, 0700); err != nil {
			t.Fatal(err)
		}
		t.Setenv(name, value)
	}
	key := "0123456789abcdef0123456789abcdef"
	web := &Web{iosPage: webPageHandler(t, webHost{quit: func() {}}, nil)}
	handler := web.IOSWebShareHandler("3426", key)
	if handler == nil {
		t.Fatal("web share handler was not created")
	}
	const base = "https://192.168.1.20:3426"
	prompt := httptest.NewRequest(http.MethodGet, base+"/", nil)
	prompt.RemoteAddr = "192.168.1.44:41000"
	prompt.Header.Set("Accept", "text/html")
	promptResponse := httptest.NewRecorder()
	handler.ServeHTTP(promptResponse, prompt)
	if promptResponse.Code != http.StatusUnauthorized || !strings.Contains(promptResponse.Body.String(), `action="`+webSignInPath+`"`) {
		t.Fatalf("expected the web key form, got %d", promptResponse.Code)
	}
	form := url.Values{"key": {key}, "back": {"/"}}
	login := httptest.NewRequest(http.MethodPost, base+webSignInPath, strings.NewReader(form.Encode()))
	login.RemoteAddr = prompt.RemoteAddr
	login.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	login.Header.Set("Origin", base)
	login.Header.Set("Sec-Fetch-Site", "same-origin")
	loginResponse := httptest.NewRecorder()
	handler.ServeHTTP(loginResponse, login)
	if loginResponse.Code != http.StatusSeeOther || loginResponse.Header().Get("Location") != "/" {
		t.Fatalf("LAN browser sign-in did not redirect to the management page: %d", loginResponse.Code)
	}
	var session *http.Cookie
	for _, cookie := range loginResponse.Result().Cookies() {
		if cookie.Secure && cookie.HttpOnly {
			session = cookie
		}
	}
	if session == nil {
		t.Fatal("LAN browser did not receive a Secure, HttpOnly sign-in cookie")
	}
	page := httptest.NewRequest(http.MethodGet, "https://192.168.1.20:3426/", nil)
	page.RemoteAddr = "192.168.1.44:41000"
	page.Header.Set("Sec-Fetch-Site", "none")
	page.AddCookie(session)
	pageResponse := httptest.NewRecorder()
	handler.ServeHTTP(pageResponse, page)
	if pageResponse.Code != http.StatusOK || !strings.Contains(pageResponse.Body.String(), "<html") {
		t.Fatalf("authenticated request from LAN peer without mTLS certificate: status=%d", pageResponse.Code)
	}
}

func TestIOSWebShareHandlerServesPageAndAPIToSeparateBrowsers(t *testing.T) {
	root := t.TempDir()
	for name, value := range map[string]string{
		"HOME":            filepath.Join(root, "home"),
		"XDG_CONFIG_HOME": filepath.Join(root, "config"),
		"XDG_CACHE_HOME":  filepath.Join(root, "cache"),
		"XDG_DATA_HOME":   filepath.Join(root, "data"),
		"XDG_STATE_HOME":  filepath.Join(root, "state"),
	} {
		if err := os.MkdirAll(value, 0700); err != nil {
			t.Fatal(err)
		}
		t.Setenv(name, value)
	}
	web := &Web{iosPage: webPageHandler(t, webHost{quit: func() {}}, nil)}
	handler := web.IOSWebShareHandler("3426", "0123456789abcdef0123456789abcdef")
	if handler == nil {
		t.Fatal("web share handler was not created")
	}
	certificate, err := gateway.MTLSStore().ServerCert(nil, []net.IP{net.IPv4(127, 0, 0, 1).To4()})
	if err != nil {
		t.Fatal(err)
	}
	ca, _, err := gateway.CA()
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(ca) {
		t.Fatal("could not trust test CA")
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	server := &http.Server{Handler: handler}
	tlsListener := tls.NewListener(listener, &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{certificate}})
	go func() { _ = server.Serve(tlsListener) }()
	t.Cleanup(func() { _ = server.Close() })
	base := "https://" + listener.Addr().String()
	pageURL, err := url.Parse(base + "/")
	if err != nil {
		t.Fatal(err)
	}
	clients := make([]*http.Client, 2)
	for i := range clients {
		jar, err := cookiejar.New(nil)
		if err != nil {
			t.Fatal(err)
		}
		clients[i] = &http.Client{
			Jar:     jar,
			Timeout: 10 * time.Second,
			Transport: &http.Transport{TLSClientConfig: &tls.Config{
				RootCAs:    roots,
				MinVersion: tls.VersionTLS12,
			}},
		}
		t.Cleanup(clients[i].Transport.(*http.Transport).CloseIdleConnections)
	}
	for i, client := range clients {
		response, err := client.Get(base + "/?k=0123456789abcdef0123456789abcdef")
		if err != nil {
			t.Fatal(err)
		}
		body, readErr := io.ReadAll(response.Body)
		_ = response.Body.Close()
		if readErr != nil || response.StatusCode != http.StatusOK || !strings.Contains(string(body), "<html") {
			t.Fatalf("browser %d did not receive the management page: status=%d readErr=%v", i, response.StatusCode, readErr)
		}
		if len(client.Jar.Cookies(pageURL)) == 0 {
			t.Fatalf("browser %d did not receive an independent sign-in cookie", i)
		}
		request, err := http.NewRequest(http.MethodGet, base+"/api/state", nil)
		if err != nil {
			t.Fatal(err)
		}
		request.Header.Set("Origin", base)
		request.Header.Set("Sec-Fetch-Site", "same-origin")
		request.Header.Set("Sec-Fetch-Mode", "cors")
		request.Header.Set("Sec-Fetch-Dest", "empty")
		response, err = client.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		var state struct {
			Agents json.RawMessage `json:"agents"`
		}
		decodeErr := json.NewDecoder(response.Body).Decode(&state)
		_ = response.Body.Close()
		if response.StatusCode != http.StatusOK || decodeErr != nil || len(state.Agents) == 0 {
			t.Fatalf("browser %d did not receive API state: status=%d decodeErr=%v", i, response.StatusCode, decodeErr)
		}
		request, err = http.NewRequest(http.MethodPost, base+"/api/settings", strings.NewReader(`{}`))
		if err != nil {
			t.Fatal(err)
		}
		request.Header.Set("Origin", "https://evil.example")
		request.Header.Set("Sec-Fetch-Site", "cross-site")
		response, err = client.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		_ = response.Body.Close()
		if response.StatusCode != http.StatusForbidden {
			t.Fatalf("browser %d cross-origin API write: %d, want %d", i, response.StatusCode, http.StatusForbidden)
		}
	}
	rotatedKey := "fedcba9876543210fedcba9876543210"
	rotated := web.IOSWebShareHandler("3426", rotatedKey)
	request, err := http.NewRequest(http.MethodGet, base+"/api/state", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Origin", base)
	request.Header.Set("Sec-Fetch-Site", "same-origin")
	request.Header.Set("Sec-Fetch-Mode", "cors")
	request.Header.Set("Sec-Fetch-Dest", "empty")
	for _, cookie := range clients[0].Jar.Cookies(pageURL) {
		request.AddCookie(cookie)
	}
	request.RemoteAddr = "192.168.1.44:41000"
	rotatedResponse := httptest.NewRecorder()
	rotated.ServeHTTP(rotatedResponse, request)
	if rotatedResponse.Code != http.StatusUnauthorized {
		t.Fatalf("old browser cookie after web key rotation: %d, want %d", rotatedResponse.Code, http.StatusUnauthorized)
	}
	unauthenticated := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS12}}, Timeout: 10 * time.Second}
	t.Cleanup(unauthenticated.Transport.(*http.Transport).CloseIdleConnections)
	request, err = http.NewRequest(http.MethodGet, base+"/api/state", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Sec-Fetch-Site", "same-origin")
	response, err := unauthenticated.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	_ = response.Body.Close()
	if response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated API request: %d, want %d", response.StatusCode, http.StatusUnauthorized)
	}
}
