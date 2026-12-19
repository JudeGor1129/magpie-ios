from pathlib import Path
import json


OVERLAY: Path = Path(__file__).resolve().parent / 'overlay'


def apply(root: Path) -> None:
  changes: dict[Path, str] = {}

  def edit(path: Path, old: str, new: str) -> None:
    text: str = changes[path] if path in changes else path.read_text()
    if text.count(old) != 1:
      raise RuntimeError(f'Unexpected proxy patch anchor in {path}: {old[:75]}')
    changes[path] = text.replace(old, new)

  proxy: Path = root / 'internal/netproxy/netproxy.go'
  edit(proxy, '\t"os"', '\t"os"\n\t"runtime"\n\t"strconv"')
  edit(proxy, 'type choiceKey struct{}', '''func iosProxyPolicy() bool {
	return runtime.GOOS == "ios" || os.Getenv("MAGPIE_IOS_GATEWAY") == "1"
}

func IOSProxyRoute(req *http.Request) (string, error) {
	if !iosProxyPolicy() {
		return "", nil
	}
	p, _, err := ForRequest(req)
	if err != nil {
		return "", err
	}
	if p == nil {
		return "direct", nil
	}
	return p.String(), nil
}

type choiceKey struct{}''')
  edit(proxy, 'if c == "direct" {', 'if c == "direct" || iosProxyPolicy() && strings.EqualFold(c, "direct") {')
  edit(proxy, 'func forURL(u *url.URL, s string) (*url.URL, error) {', '''func forURL(u *url.URL, s string) (*url.URL, error) {
	if iosProxyPolicy() {
		if s == "" || loopback(u.Hostname()) {
			return nil, nil
		}
		return forChoice(s)
	}''')
  edit(proxy, 'func loopback(host string) bool {', '''func loopback(host string) bool {
	if iosProxyPolicy() {
		host = strings.ToLower(strings.TrimSuffix(host, "."))
	}''')
  edit(proxy, 'func System() Proxy {', '''func System() Proxy {
	if iosProxyPolicy() {
		return Proxy{}
	}''')
  edit(proxy, '\treturn url.Parse(s)', '''	u, err := url.Parse(s)
	if iosProxyPolicy() {
		if err != nil || u.Hostname() == "" || strings.HasSuffix(u.Host, ":") {
			return nil, fmt.Errorf("invalid proxy address")
		}
		switch u.Scheme {
		case "http", "https", "socks5", "socks5h":
		default:
			return nil, fmt.Errorf("unsupported proxy scheme")
		}
		if port := u.Port(); port != "" {
			if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
				return nil, fmt.Errorf("invalid proxy port")
			}
		}
	}
	return u, err''')
  edit(proxy, 's = strings.TrimSpace(settings.Shared().Proxy)\n\t}', '''s = strings.TrimSpace(settings.Shared().Proxy)
	}
	if iosProxyPolicy() {
		if s == "" || strings.EqualFold(s, "direct") {
			return withProxy(env, "", nil)
		}
		u, err := Parse(s)
		if err != nil {
			return withProxy(env, DeadProxy, nil)
		}
		return withProxy(env, u.String(), nil)
	}''')
  edit(proxy, '\tdefer func() { proxy = Redact(proxy) }()', '''	defer func() { proxy = Redact(proxy) }()
	if iosProxyPolicy() {
		s := strings.TrimSpace(settings.Shared().Proxy)
		if s == "" || strings.EqualFold(s, "direct") {
			return "", "off"
		}
		return s, "settings"
	}''')

  edit(proxy, '''	if d.moved() {
		d.CloseIdleConnections()
	}''', '''	choice, err := IOSProxyRoute(req)
	if err != nil {
		if req.Body != nil {
			req.Body.Close()
		}
		return nil, err
	}
	if choice == "" {
		if d.moved() {
			d.CloseIdleConnections()
		}
		choice = Resolve(choiceOf(req.Context()))
	}''')
  edit(proxy, 'route{choice: Resolve(choiceOf(req.Context())),', 'route{choice: choice,')
  sockets: Path = root / 'internal/gateway/codex_socket_keep.go'
  edit(sockets, '\t"github.com/coder/websocket"',
       '\t"github.com/coder/websocket"\n\t"github.com/yetone/magpie/internal/netproxy"')
  edit(sockets, '\th := sha256.New()', '''	h := sha256.New()
	if route, err := netproxy.IOSProxyRoute(req); err != nil {
		return ""
	} else if route != "" {
		h.Write([]byte(route))
		h.Write([]byte{0})
	}''')

  edit(proxy, 'type dispatch struct {', 'type dispatch struct {\n\trecency iosRecency')
  edit(proxy, 'type route struct {', 'type route struct {\n\towner iosOwner')
  edit(proxy, 'r := route{choice: choice,', 'iosHandshakeSent(req.Context(),choice)\n\tr := route{owner: iosRequestPool(req), choice: choice,')
  edit(proxy, 'if t, ok := d.own[r]; ok {', 'if iosProxyPolicy() {d.recency.touch(r)}\n\tif t, ok := d.own[r]; ok {')
  edit(proxy, 'if len(d.own) >= 32 {', 'if iosProxyPolicy() && len(d.own)>=32 {d.iosEvict()} else if len(d.own) >= 32 {')
  edit(proxy, 'd.own[r] = t', 'if iosProxyPolicy() && (t.IdleConnTimeout==0 || t.IdleConnTimeout>90*time.Second) { t.IdleConnTimeout=90*time.Second }\n\td.own[r] = t')
  edit(proxy, 'if err != nil || u.Hostname() == "" || strings.HasSuffix(u.Host, ":") {', 'if err != nil || u.Hostname() == "" || strings.HasSuffix(u.Host, ":") || u.Path!="" && u.Path!="/" || u.RawQuery!="" || u.ForceQuery || u.Fragment!="" {')
  provider: Path = root / 'internal/provider/proxy.go'
  edit(provider,'ctx = netproxy.With(ctx, p.ProxyChoiceFor(p.modelOf(ctx)))',"""ctx = netproxy.With(ctx, p.ProxyChoiceFor(p.modelOf(ctx)))
    var owner string
    if p.Account != nil { owner="account:"+accountKey(p.Account.User) } else if p.Key!="" { owner="key:"+keyID(p.Key) }
    ctx=netproxy.IOSWithOwner(ctx,p.ID,owner)""")
  edit(provider,'return netproxy.With(ctx, ProxyOfLogin(id, user))','return netproxy.IOSWithOwner(netproxy.With(ctx,ProxyOfLogin(id,user)),id,"account:"+accountKey(user))')
  edit(provider,'return netproxy.With(ctx, ProxyOf(id))','return netproxy.IOSWithOwner(netproxy.With(ctx,ProxyOf(id)),id,"")')
  edit(sockets,'type codexKept struct {','type codexKept struct {\n\tiosHandshake netproxy.IOSHandshake')
  edit(sockets,'h.Write([]byte(route))','h.Write([]byte(netproxy.IOSSocketScope(req)))\n\th.Write([]byte(route))')
  dial: Path = sockets.parent / 'codex_socket.go'
  edit(dial, 'case netproxy.FreshAsked(req.Context()):','case !k.iosHandshake.Matches(req):\n\t\tk.close()\n\t\twhy="proxy route changed"\n\tcase netproxy.FreshAsked(req.Context()):')
  edit(dial, 'websocket.Dial(ctx, u.String(),', 'websocket.Dial(k.iosHandshake.Observe(ctx), u.String(),')
  group: Path = proxy.parent / 'group.go'
  edit(group, 'type memberHealth struct {','type memberHealth struct {\n\tiosGeneration uint64\n\tiosMisses int')
  edit(group, 'now := groupNow()\n\tgroupState.Lock()', """now := groupNow()
  keys:=make(map[string]string,len(ms))
  for _,node:=range ms { keys[node.ID]=iosMemberKey(node) }
  groupState.Lock()""")
  edit(group,'healthOf(m.ID).downUntil.After(now)','healthOf(keys[m.ID]).downUntil.After(now)')
  edit(group,'healthOf(m.ID).latency','iosRecentLatency(healthOf(keys[m.ID]), now)')
  edit(group,'healthOf(a.ID).downUntil.Compare(healthOf(b.ID).downUntil)','healthOf(keys[a.ID]).downUntil.Compare(healthOf(keys[b.ID]).downUntil)')
  edit(group,'h := healthOf(m.ID)\n\th.downUntil, h.fails', 'h := healthOf(iosMemberKey(m))\n\th.iosGeneration++\n\th.iosMisses=0\n\th.downUntil, h.fails')
  edit(group,'h := healthOf(m.ID)\n\twait := GroupSkip', 'h := healthOf(iosMemberKey(m))\n\th.iosGeneration++\n\tiosRecordFailure(h)\n}\n\nfunc iosRecordFailure(h *memberHealth) {\n\twait := GroupSkip')
  edit(group,'func probeMembers(ms []settings.NamedProxy) {','func probeMembers(ms []settings.NamedProxy) {\n\tif iosProxyPolicy() {iosProbeMembers(ms); return}')
  changes[proxy.parent/'ios_network_pool.go']=(OVERLAY/'ios_network_pool.go').read_text()
  changes[proxy.parent/'ios_network_pool_test.go']=(OVERLAY/'ios_network_pool_test.go').read_text()

  assets: Path = root / 'internal/gui/assets'
  rows_api: Path = assets.parent / 'proxies.go'
  edit(rows_api, 'type savedProxyJSON struct {', 'type savedProxyJSON struct {\n\tIOSProbe *netproxy.IOSProbeStatus `json:"iosProbe,omitempty"`')
  edit(rows_api, 'out = append(out, row)', 'row.IOSProbe = netproxy.IOSLastProbe(p)\n\t\tout = append(out, row)')
  edit(assets / 'proxies.js', 'else if (out) line.push(proxyCheckLine(out));', '''else if (out) line.push(proxyCheckLine(out));
    if (!chk?.busy && p.iosProbe?.retryAt > Date.now()) {
      const until = new Date(p.iosProbe.retryAt).toLocaleTimeString();
      line.push(t("Lower priority until {time}", { time: until }));
    } else if (!chk?.busy && p.iosProbe?.ms > 0) {
      line.push(t("Recent TCP latency {ms} ms", { ms: p.iosProbe.ms }));
    }''')
  app: Path = assets / 'app.js'
  edit(app, 'const cur = !s.proxy ? "auto" : s.proxy === "direct" ? "off" :',
       'const cur = !s.proxy || s.proxySource === "off" ? "off" :')
  edit(app, '[["auto", t("Auto")], ["off", t("Off")], ["custom", t("Custom")]]',
       '[["off", t("Direct")], ["custom", t("Custom")]]')
  edit(app, '''  const sub = $("#proxySub");
  sub.textContent = {
    settings: t("Requests to vendors without a proxy of their own, and update checks, go through {proxy}", { proxy: proxyDisplay(s.proxyNow) }),
    system: t("Following the system proxy, {proxy}", { proxy: proxyDisplay(s.proxyNow) }),
    environment: t("Following HTTPS_PROXY, {proxy}", { proxy: proxyDisplay(s.proxyNow) }),
    off: t("Off: requests to vendors without a proxy of their own, and update checks, go direct"),
    down: t("Nothing answers at the proxy found, {proxy}; requests go direct until it runs again", { proxy: proxyDisplay(s.proxyNow) }),
    none: t("No system proxy found; requests to vendors without a proxy of their own, and update checks, go direct"),
  }[s.proxySource] || "";''', '''  const sub = $("#proxySub");
  sub.textContent = cur === "off" ? t("No app proxy by default. iOS network and VPN rules still apply.")
    : s.proxyNow ? t("Default app proxy is {proxy}. iOS network and VPN rules still apply.", { proxy: proxyDisplay(s.proxyNow) })
    : t("The selected proxy is unavailable. Check its settings.");''')
  edit(app, 'direct: "Requests to it go direct, whatever the proxy in Settings",',
       'direct: "This provider uses no app proxy. iOS network and VPN rules still apply.",')
  captions: dict[str, tuple[str, ...]] = {
    'Recent TCP latency {ms} ms': ('近期 TCP 延迟 {ms} 毫秒', '近期 TCP 延遲 {ms} 毫秒', '直近の TCP 遅延 {ms} ミリ秒', 'Letzte TCP-Latenz {ms} ms'),
    'Lower priority until {time}': ('已降低优先级至 {time}', '已降低優先順序至 {time}', '{time} まで優先度を下げます', 'Niedrigere Priorität bis {time}'),
    'No app proxy by default. iOS network and VPN rules still apply.': (
      '默认不使用应用内代理。iOS 网络和 VPN 规则仍然生效。', '預設不使用 App 內代理。iOS 網路和 VPN 規則仍然生效。',
      '既定ではアプリ内プロキシを使いません。iOS のネットワークと VPN の設定は引き続き適用されます。',
      'Standardmäßig kein App-Proxy. Die Netzwerk- und VPN-Regeln von iOS gelten weiterhin.'),
    'Default app proxy is {proxy}. iOS network and VPN rules still apply.': (
      '应用内默认代理为 {proxy}。iOS 网络和 VPN 规则仍然生效。', 'App 內預設代理為 {proxy}。iOS 網路和 VPN 規則仍然生效。',
      '既定のアプリ内プロキシは {proxy} です。iOS のネットワークと VPN の設定は引き続き適用されます。',
      'Standard-Proxy der App ist {proxy}. Die Netzwerk- und VPN-Regeln von iOS gelten weiterhin.'),
    'The selected proxy is unavailable. Check its settings.': (
      '所选代理不可用，请检查代理设置。', '所選代理無法使用，請檢查代理設定。',
      '選択したプロキシを利用できません。設定を確認してください。', 'Der gewählte Proxy ist nicht verfügbar. Bitte die Einstellungen prüfen.'),
    'This provider uses no app proxy. iOS network and VPN rules still apply.': (
      '此服务商不使用应用内代理。iOS 网络和 VPN 规则仍然生效。', '此服務商不使用 App 內代理。iOS 網路和 VPN 規則仍然生效。',
      'このプロバイダーにはアプリ内プロキシを使いません。iOS のネットワークと VPN の設定は引き続き適用されます。',
      'Für diesen Anbieter wird kein App-Proxy verwendet. Die Netzwerk- und VPN-Regeln von iOS gelten weiterhin.'),
  }
  for i, lang in enumerate(('zh', '"zh-TW"', 'ja', 'de')):
    marker: str = f'\n  {lang}: {{\n'
    rows: str = ''.join(f'    {json.dumps(k)}: {json.dumps(v[i], ensure_ascii=False)},\n' for k, v in captions.items())
    edit(assets / 'i18n.js', marker, marker + rows)

  for folder, name in ((proxy.parent, 'ios_network_test.go'), (sockets.parent, 'ios_network_socket_test.go')):
    changes[folder / name] = (OVERLAY / name).read_text()
  for path, content in changes.items():
    path.write_text(content)
