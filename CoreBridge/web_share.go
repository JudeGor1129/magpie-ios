package main

import "C"

import (
	"crypto/tls"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/yetone/magpie/internal/gateway"
	"github.com/yetone/magpie/internal/gui"
)

const defaultWebSharePort = 3426

type webShareConfig struct {
	Host string `json:"host"`
	Port int    `json:"port"`
}

type webShareReply struct {
	Enabled       bool     `json:"enabled"`
	Host          string   `json:"host,omitempty"`
	Port          int      `json:"port"`
	Addresses     []string `json:"addresses"`
	LANURL        string   `json:"lanURL,omitempty"`
	WebKey        string   `json:"webKey,omitempty"`
	CAFingerprint string   `json:"caFingerprint,omitempty"`
	CACertificate string   `json:"caCertificate,omitempty"`
	Error         string   `json:"error,omitempty"`
}

type webShareListener struct {
	server      *http.Server
	socket      net.Listener
	host        string
	port        int
	key         string
	addresses   []string
	ca          string
	fingerprint string
	ended       atomic.Bool
	stop        chan struct{}
}

var savedWebShare webShareConfig
var activeWebShare *webShareListener
var webShareStatusError string
var webShareBusyCount atomic.Int64

func webShareConfigPath() string { return filepath.Join(runtimeRoot, "web-share.json") }

func loadWebShareConfig() webShareConfig {
	c := webShareConfig{Port: defaultWebSharePort}
	b, err := os.ReadFile(webShareConfigPath())
	if err == nil {
		_ = json.Unmarshal(b, &c)
	}
	if c.Port < 1024 || c.Port > 65535 {
		c.Port = defaultWebSharePort
	}
	if c.Host != "" {
		ip := net.ParseIP(strings.TrimSpace(c.Host))
		if ip == nil || ip.To4() == nil || c.Host != ip.To4().String() || !ip.IsPrivate() || ip.IsLoopback() || ip.IsUnspecified() || ip.IsLinkLocalUnicast() {
			c.Host = ""
		}
	}
	return c
}

func persistWebShareConfig(c webShareConfig) error {
	b, err := json.Marshal(c)
	if err != nil {
		return errors.New("无法编码网页共享设置。")
	}
	f, err := os.CreateTemp(runtimeRoot, ".web-share-*")
	if err != nil {
		return errors.New("无法保存网页共享设置。")
	}
	name := f.Name()
	defer os.Remove(name)
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(append(b, '\n'))
	}
	if err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(name, webShareConfigPath())
	}
	if err != nil {
		return errors.New("无法保存网页共享设置。")
	}
	return nil
}

func lanShareInterface(name string) bool {
	for _, prefix := range []string{"en", "bridge"} {
		suffix := strings.TrimPrefix(name, prefix)
		if suffix == name || suffix == "" {
			continue
		}
		digits := true
		for _, r := range suffix {
			if r < '0' || r > '9' {
				digits = false
				break
			}
		}
		if digits {
			return true
		}
	}
	return false
}

func webIPv4AddressesFrom(interfaces []net.Interface, interfaceAddrs func(net.Interface) ([]net.Addr, error)) []string {
	seen := map[string]bool{}
	var out []string
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 || !lanShareInterface(iface.Name) {
			continue
		}
		addrs, err := interfaceAddrs(iface)
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			var ip net.IP
			switch a := addr.(type) {
			case *net.IPNet:
				ip = a.IP
			case *net.IPAddr:
				ip = a.IP
			}
			ip = ip.To4()
			if ip == nil || !ip.IsPrivate() || ip.IsLoopback() || ip.IsUnspecified() || ip.IsLinkLocalUnicast() || ip.IsMulticast() {
				continue
			}
			address := ip.String()
			if !seen[address] {
				seen[address] = true
				out = append(out, address)
			}
		}
	}
	sort.Strings(out)
	return out
}

func webIPv4Addresses() []string {
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	return webIPv4AddressesFrom(interfaces, func(iface net.Interface) ([]net.Addr, error) {
		return iface.Addrs()
	})
}

func validateWebShareHost(host string, port int, addresses []string) error {
	ip := net.ParseIP(strings.TrimSpace(host))
	if ip == nil || ip.To4() == nil || host != ip.To4().String() {
		return errors.New("请选择当前局域网网卡上的私有 IPv4 地址。")
	}
	ip = ip.To4()
	if !ip.IsPrivate() || ip.IsLoopback() || ip.IsUnspecified() || ip.IsLinkLocalUnicast() {
		return errors.New("网页共享仅支持私有 IPv4 地址。")
	}
	if port < 1024 || port > 65535 {
		return errors.New("网页共享端口范围为 1024 到 65535。")
	}
	for _, candidate := range addresses {
		if candidate == ip.String() {
			return nil
		}
	}
	return errors.New("局域网地址不可用，请刷新地址后重新启用共享。")
}

func sameWebShareAddresses(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func closeWebShare() {
	share := activeWebShare
	if share == nil {
		return
	}
	activeWebShare = nil
	close(share.stop)
	_ = share.server.Close()
	_ = share.socket.Close()
}

func webShareRequestBusy(r *http.Request) bool {
	if r.Method == http.MethodHead || r.Method == http.MethodOptions {
		return false
	}
	if strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		return false
	}
	if strings.Contains(strings.ToLower(r.Header.Get("Accept")), "text/event-stream") {
		return false
	}
	path := strings.ToLower(r.URL.Path)
	for _, suffix := range []string{"/poll", "/long-poll", "/events", "/watch", "/wait", "/stream"} {
		if path == strings.TrimPrefix(suffix, "/") || strings.HasSuffix(path, suffix) {
			return false
		}
	}
	return true
}

func webShareBusyHandler(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !webShareRequestBusy(r) {
			next.ServeHTTP(w, r)
			return
		}
		webShareBusyCount.Add(1)
		defer webShareBusyCount.Add(-1)
		next.ServeHTTP(w, r)
	})
}

func newWebShare(ln net.Listener, host string, port int, key string, addresses []string, handler http.Handler) (*webShareListener, error) {
	ips := make([]net.IP, 0, len(addresses))
	for _, address := range addresses {
		if ip := net.ParseIP(address).To4(); ip != nil {
			ips = append(ips, ip)
		}
	}
	cert, err := gateway.MTLSStore().ServerCert(nil, ips)
	if err != nil {
		return nil, errors.New("无法生成网页共享 TLS 证书。")
	}
	ca, fingerprint, err := gateway.CA()
	if err != nil {
		return nil, errors.New("无法获取 Magpie CA 证书。")
	}
	cfg := &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{cert}}
	server := &http.Server{Handler: webShareBusyHandler(handler), ReadHeaderTimeout: 15 * time.Second, IdleTimeout: 90 * time.Second, ErrorLog: log.New(io.Discard, "", 0)}
	return &webShareListener{
		server:      server,
		socket:      tls.NewListener(ln, cfg),
		host:        host,
		port:        port,
		key:         key,
		addresses:   append([]string(nil), addresses...),
		ca:          string(ca),
		fingerprint: fingerprint,
		stop:        make(chan struct{}),
	}, nil
}

func (s *webShareListener) serve() {
	_ = s.server.Serve(s.socket)
	s.ended.Store(true)
}

func watchWebShare(share *webShareListener) {
	go func() {
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-share.stop:
				return
			case <-ticker.C:
				runtimeLock.Lock()
				if activeWebShare != share {
					runtimeLock.Unlock()
					return
				}
				addresses := webIPv4Addresses()
				if share.ended.Load() || !sameWebShareAddresses(share.addresses, addresses) || validateWebShareHost(share.host, share.port, addresses) != nil {
					closeWebShare()
					webShareStatusError = "局域网地址已变化或不可用，网页共享已停止；刷新地址后重新启用。"
					runtimeLock.Unlock()
					return
				}
				runtimeLock.Unlock()
			}
		}
	}()
}

func configureWebShare(host string, port int, enabled bool, rotate bool) error {
	if !enabled {
		closeWebShare()
		webShareStatusError = ""
		return nil
	}
	if runtimeWeb == nil {
		return errors.New("请先启动 Magpie。")
	}
	if port == 0 {
		port = savedWebShare.Port
	}
	if port < 1024 || port > 65535 {
		return errors.New("网页共享端口范围为 1024 到 65535。")
	}
	addresses := webIPv4Addresses()
	if len(addresses) == 0 {
		return errors.New("没有可用的局域网私有 IPv4 地址，请刷新地址后重试。")
	}
	if host == "" {
		return errors.New("请选择局域网地址；如果没有地址，请刷新地址后重试。")
	}
	if err := validateWebShareHost(host, port, addresses); err != nil {
		return err
	}
	if activeWebShare != nil && activeWebShare.host == host && activeWebShare.port == port && !rotate && !activeWebShare.ended.Load() && sameWebShareAddresses(activeWebShare.addresses, addresses) {
		webShareStatusError = ""
		return nil
	}
	closeWebShare()
	key := gui.NewWebKey()
	ln, err := net.Listen("tcp4", net.JoinHostPort(host, strconv.Itoa(port)))
	if err != nil {
		return errors.New("无法监听所选局域网地址，请检查本地网络权限和端口。")
	}
	handler := runtimeWeb.IOSWebShareHandler(strconv.Itoa(port), key)
	if handler == nil {
		_ = ln.Close()
		return errors.New("Magpie 管理网页尚未准备好，请稍后重试。")
	}
	share, err := newWebShare(ln, host, port, key, addresses, handler)
	if err != nil {
		_ = ln.Close()
		return err
	}
	config := webShareConfig{Host: host, Port: port}
	if err = persistWebShareConfig(config); err != nil {
		_ = share.server.Close()
		_ = share.socket.Close()
		return err
	}
	savedWebShare = config
	activeWebShare = share
	webShareStatusError = ""
	go share.serve()
	watchWebShare(share)
	return nil
}

func currentWebShareReply(reveal bool) webShareReply {
	addresses := webIPv4Addresses()
	if activeWebShare != nil && (activeWebShare.ended.Load() || !sameWebShareAddresses(activeWebShare.addresses, addresses) || validateWebShareHost(activeWebShare.host, activeWebShare.port, addresses) != nil) {
		closeWebShare()
		webShareStatusError = "局域网地址已变化或不可用，网页共享已停止；刷新地址后重新启用。"
	}
	r := webShareReply{Host: savedWebShare.Host, Port: savedWebShare.Port, Addresses: addresses, Error: webShareStatusError}
	if activeWebShare != nil {
		r.Enabled = true
		r.Host = activeWebShare.host
		r.Port = activeWebShare.port
		r.LANURL = "https://" + net.JoinHostPort(activeWebShare.host, strconv.Itoa(activeWebShare.port)) + "/"
		r.CAFingerprint = activeWebShare.fingerprint
		r.CACertificate = activeWebShare.ca
		if reveal {
			r.WebKey = activeWebShare.key
		}
	}
	if runtimeWeb == nil && r.Error == "" {
		r.Error = "Magpie 尚未启动。"
	} else if len(addresses) == 0 && r.Error == "" {
		r.Error = "没有可用的局域网私有 IPv4 地址，请刷新地址后重试。"
	}
	return r
}

func webShareInfoJSON(reveal bool) *C.char {
	b, err := json.Marshal(currentWebShareReply(reveal))
	if err != nil {
		return C.CString(`{"enabled":false,"port":3426,"addresses":null,"error":"无法读取网页共享状态。"}`)
	}
	return C.CString(string(b))
}

//export MagpieWebShareInfo
func MagpieWebShareInfo(reveal C.int) (result *C.char) {
	runtimeLock.Lock()
	defer runtimeLock.Unlock()
	defer func() {
		if recover() != nil {
			result = C.CString(`{"enabled":false,"port":3426,"addresses":null,"error":"无法读取网页共享状态。"}`)
		}
	}()
	return webShareInfoJSON(reveal != 0)
}

//export MagpieSetWebShare
func MagpieSetWebShare(host *C.char, port *C.char, enabled C.int, rotate C.int) (result *C.char) {
	runtimeLock.Lock()
	defer runtimeLock.Unlock()
	defer func() {
		if recover() != nil {
			closeWebShare()
			result = C.CString(`{"enabled":false,"port":3426,"addresses":null,"error":"网页共享设置失败，局域网访问已关闭。"}`)
		}
	}()
	h := ""
	if host != nil {
		h = strings.TrimSpace(C.GoString(host))
	}
	p := 0
	if enabled != 0 && port != nil {
		var err error
		p, err = strconv.Atoi(strings.TrimSpace(C.GoString(port)))
		if err != nil {
			webShareStatusError = "网页共享端口无效。"
			return webShareInfoJSON(false)
		}
	}
	webShareStatusError = ""
	if err := configureWebShare(h, p, enabled != 0, rotate != 0); err != nil {
		webShareStatusError = err.Error()
	}
	return webShareInfoJSON(false)
}

//export MagpieWebShareBusy
func MagpieWebShareBusy() C.int {
	return C.int(webShareBusyCount.Load())
}
