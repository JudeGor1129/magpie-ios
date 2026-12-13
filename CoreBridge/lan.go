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
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/yetone/magpie/internal/access"
	"github.com/yetone/magpie/internal/gateway"
	"github.com/yetone/magpie/internal/gui"
)

type localGatewayConfig struct {
	Host  string `json:"host"`
	Port  int    `json:"port"`
	KeyID string `json:"keyID"`
}

type localGatewayReply struct {
	Enabled       bool     `json:"enabled"`
	Host          string   `json:"host,omitempty"`
	Port          int      `json:"port"`
	LocalURL      string   `json:"localURL,omitempty"`
	LANURL        string   `json:"lanURL,omitempty"`
	APIKey        string   `json:"apiKey,omitempty"`
	KeyReady      bool     `json:"keyReady"`
	CAFingerprint string   `json:"caFingerprint,omitempty"`
	CACertificate string   `json:"caCertificate,omitempty"`
	Error         string   `json:"error,omitempty"`
	Addresses     []string `json:"addresses"`
}

type sharedListener struct {
	server      *http.Server
	socket      net.Listener
	ended       atomic.Bool
	ca          string
	fingerprint string
}

var savedGateway localGatewayConfig
var activeLAN *sharedListener
var gatewayStatusError string

func gatewayConfigPath() string { return filepath.Join(runtimeRoot, "local-gateway.json") }

func localIPv4Addresses() []string {
	ifs, err := net.Interfaces()
	if err != nil {
		return nil
	}
	seen := map[string]bool{}
	var out []string
	for _, iface := range ifs {
		if iface.Flags&net.FlagUp == 0 {
			continue
		}
		addrs, err := iface.Addrs()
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
			if ip == nil || !ip.IsPrivate() || ip.IsLoopback() || ip.IsUnspecified() || ip.IsLinkLocalUnicast() {
				continue
			}
			s := ip.String()
			if !seen[s] {
				seen[s] = true
				out = append(out, s)
			}
		}
	}
	return out
}

func validateLANHost(host string, port int) error {
	ip := net.ParseIP(strings.TrimSpace(host))
	if ip == nil || ip.To4() == nil || host != ip.To4().String() {
		return errors.New("请选择本机的私有 IPv4 地址。")
	}
	ip = ip.To4()
	if !ip.IsPrivate() || ip.IsLoopback() || ip.IsUnspecified() || ip.IsLinkLocalUnicast() {
		return errors.New("仅支持私有 IPv4 地址。")
	}
	if port < 1024 || port > 65535 {
		return errors.New("端口范围为 1024 到 65535。")
	}
	for _, candidate := range localIPv4Addresses() {
		if candidate == ip.String() {
			return nil
		}
	}
	return errors.New("所选地址已不可用，请重新选择。")
}

func persistGatewayConfig(c localGatewayConfig) error {
	b, err := json.Marshal(c)
	if err != nil {
		return errors.New("cannot encode gateway settings")
	}
	f, err := os.CreateTemp(runtimeRoot, ".local-gateway-*")
	if err != nil {
		return errors.New("cannot save gateway settings")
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
		err = os.Rename(name, gatewayConfigPath())
	}
	if err != nil {
		return errors.New("cannot save gateway settings")
	}
	return nil
}

func loadGatewayConfig() localGatewayConfig {
	var c localGatewayConfig
	b, err := os.ReadFile(gatewayConfigPath())
	if err != nil || json.Unmarshal(b, &c) != nil {
		c = localGatewayConfig{}
	}
	if c.Port < 1024 || c.Port > 65535 {
		c.Port = 3425
	}
	return c
}

func reserveGatewayAddress(host string, port int) (string, error) {
	addr := net.JoinHostPort(host, strconv.Itoa(port))
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return "", err
	}
	actual := ln.Addr().String()
	_ = ln.Close()
	return actual, nil
}

func localAddress() string {
	gw := gui.ServedGateway()
	if gw == nil {
		return ""
	}
	addr := gw.IOSAddress()
	if !strings.HasPrefix(addr, "127.0.0.1:") {
		return ""
	}
	return addr
}

func keyAvailable() bool {
	keys, err := access.List()
	if err != nil {
		return false
	}
	for _, key := range keys {
		if key.ID == savedGateway.KeyID && !key.Off {
			return true
		}
	}
	return false
}

func prepareKey(rotate bool) error {
	if savedGateway.KeyID != "" && !rotate {
		if !keyAvailable() {
			return errors.New("网关密钥已停用或移除，请在网关管理中启用或重新生成。")
		}
		return nil
	}
	if savedGateway.KeyID != "" && keyAvailable() {
		if _, err := access.Update("rotate-key", access.Change{Key: savedGateway.KeyID}); err != nil {
			return errors.New("无法更新网关密钥。")
		}
		return nil
	}
	secret, err := access.Update("add-key", access.Change{Name: "Magpie iOS"})
	if err != nil {
		return errors.New("无法生成 Magpie 网关密钥。")
	}
	id, ok := access.Authenticate(secret)
	if !ok || id.KeyID == "" {
		return errors.New("网关密钥不可用。")
	}
	c := savedGateway
	c.KeyID = id.KeyID
	if persistGatewayConfig(c) != nil {
		_, _ = access.Update("remove-key", access.Change{Key: id.KeyID})
		return errors.New("无法保存网关设置。")
	}
	savedGateway = c
	return nil
}

func closeLAN() {
	if activeLAN != nil {
		_ = activeLAN.socket.Close()
		_ = activeLAN.server.Close()
		activeLAN = nil
	}
}

func newShare(ln net.Listener, host string, gw *gateway.Server) (*sharedListener, error) {
	cert, err := gateway.MTLSStore().ServerCert(nil, []net.IP{net.ParseIP(host)})
	if err != nil {
		return nil, errors.New("无法生成网关 TLS 证书。")
	}
	ca, fingerprint, err := gateway.CA()
	if err != nil {
		return nil, errors.New("无法获取网关 CA 证书。")
	}
	cfg := &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{cert}, ClientAuth: tls.RequestClientCert}
	handler := gw.IOSShare()
	s := &http.Server{Handler: handler, ReadHeaderTimeout: 15 * time.Second, IdleTimeout: 90 * time.Second, ErrorLog: log.New(io.Discard, "", 0)}
	share := &sharedListener{server: s, socket: tls.NewListener(ln, cfg), ca: string(ca), fingerprint: fingerprint}
	return share, nil
}

func (s *sharedListener) serve() {
	_ = s.server.Serve(s.socket)
	s.ended.Store(true)
}

func currentGatewayReply(reveal bool) localGatewayReply {
	addresses := localIPv4Addresses()
	addr := localAddress()
	if activeLAN != nil && (addr == "" || activeLAN.ended.Load() || validateLANHost(savedGateway.Host, savedGateway.Port) != nil) {
		closeLAN()
		gatewayStatusError = "共享地址已不可用，局域网访问已关闭。"
	}
	r := localGatewayReply{Host: savedGateway.Host, Port: savedGateway.Port, Addresses: addresses, Error: gatewayStatusError}
	if addr != "" {
		r.LocalURL = "http://" + addr + "/v1"
		r.KeyReady = keyAvailable()
		if reveal && r.KeyReady {
			secret, err := access.Update("copy-key", access.Change{Key: savedGateway.KeyID})
			if identity, ok := access.Authenticate(secret); err == nil && ok && identity.KeyID == savedGateway.KeyID {
				r.APIKey = secret
			} else {
				r.Error = "密钥已失效，请在网关管理中检查。"
			}
		}
	} else {
		r.Error = "本机网关未在监听，请检查网关运行状态。"
	}
	if activeLAN != nil {
		r.Enabled = true
		r.LANURL = "https://" + activeLAN.socket.Addr().String() + "/v1"
		r.CAFingerprint = activeLAN.fingerprint
		r.CACertificate = activeLAN.ca
	}
	return r
}

func gatewayInfoJSON(reveal bool) *C.char {
	b, err := json.Marshal(currentGatewayReply(reveal))
	if err != nil {
		return C.CString(`{"error":"无法读取网关状态。"}`)
	}
	return C.CString(string(b))
}

func moveLocal(gw *gateway.Server, addr string) error {
	if gw.IOSAddress() == addr {
		return nil
	}
	if os.Setenv("MAGPIE_ADDR", addr) != nil || gw.Relisten() != nil || gw.IOSAddress() != addr {
		return errors.New("本机端口不可用，请选择其他端口。")
	}
	return nil
}

func configureProxy(host string, port int, enable bool, rotate bool) error {
	gw := gui.ServedGateway()
	oldAddr := localAddress()
	if gw == nil || oldAddr == "" {
		closeLAN()
		return errors.New("请先启动本机网关。")
	}
	if rotate {
		return prepareKey(true)
	}
	closeLAN()
	if port < 1024 || port > 65535 {
		return errors.New("端口范围为 1024 到 65535。")
	}
	c := savedGateway
	c.Port = port
	if enable {
		if err := validateLANHost(host, port); err != nil {
			return err
		}
		if !keyAvailable() {
			return errors.New("请先启用或重新生成网关密钥。")
		}
		c.Host = host
	}
	var share *sharedListener
	if enable {
		ln, err := net.Listen("tcp4", net.JoinHostPort(host, strconv.Itoa(port)))
		if err != nil {
			return errors.New("无法监听该局域网地址，请检查网络权限和端口。")
		}
		share, err = newShare(ln, host, gw)
		if err != nil {
			_ = ln.Close()
			return err
		}
	}
	err := moveLocal(gw, net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err == nil && persistGatewayConfig(c) != nil {
		err = errors.New("无法保存网关配置，局域网访问已关闭。")
	}
	if err != nil {
		if share != nil {
			_ = share.socket.Close()
		}
		_ = os.Setenv("MAGPIE_ADDR", oldAddr)
		if moveLocal(gw, oldAddr) != nil {
			return errors.New("局域网已关闭，本机端口恢复失败，请检查端口占用。")
		}
		return err
	}
	savedGateway = c
	activeLAN = share
	if share != nil {
		go share.serve()
	}
	return nil
}

//export MagpieSetLocalGateway
func MagpieSetLocalGateway(host *C.char, port *C.char, enabled C.int, rotate C.int) (result *C.char) {
	runtimeLock.Lock()
	defer runtimeLock.Unlock()
	defer func() {
		if recover() != nil {
			closeLAN()
			result = C.CString(`{"error":"网关设置失败，局域网访问已关闭。"}`)
		}
	}()
	h := strings.TrimSpace(C.GoString(host))
	p, _ := strconv.Atoi(strings.TrimSpace(C.GoString(port)))
	gatewayStatusError = ""
	if err := configureProxy(h, p, enabled != 0, rotate != 0); err != nil {
		gatewayStatusError = err.Error()
	}
	return gatewayInfoJSON(false)
}

//export MagpieLocalGatewayInfo
func MagpieLocalGatewayInfo(reveal C.int) (result *C.char) {
	runtimeLock.Lock()
	defer runtimeLock.Unlock()
	defer func() {
		if recover() != nil {
			result = C.CString(`{"error":"无法读取网关状态。"}`)
		}
	}()
	return gatewayInfoJSON(reveal != 0)
}
