from pathlib import Path
from typing import Callable


def apply(root: Path, edit: Callable[..., None]) -> None:
  source: Path = Path(__file__).parent / 'overlay'
  gui: Path = root / 'internal/gui'
  provider: Path = root / 'internal/provider'
  plugin: Path = root / 'internal/plugin'
  bridge: Path = root / 'cmd/magpieios'
  for path, files in [(plugin, ['mobile_node.go', 'mobile_node_test.go', 'mobile_auth.go', 'mobile_auth_test.go']), (bridge, ['mobile_node_zip_test.go', 'ios_usage_host.go', 'ios_usage_host_test.go']), (provider, ['ios_usage_bindings.go', 'ios_usage_bindings_test.go'])]:
    for name in files:
      (path / name).write_bytes((source / name).read_bytes())
  (bridge / 'testdata' / 'ChatGPT-Usage-1.1.0.zip').write_bytes((source / 'testdata' / 'ChatGPT-Usage-1.1.0.zip').read_bytes())
  edit(plugin / 'mobile_worker.go', 'switch strings.TrimPrefix(args.Path, "node:") {\n\t\t\tcase "http", "path", "path/posix", "url", "buffer", "os", "fs", "fs/promises", "crypto", "zlib", "bun":', 'if iosWorkerBuiltin(args.Path) {')
  edit(plugin / 'page.go', 'var PageReads = []string{"usage:summary", "usage:day", "providers:list"}', 'var PageReads = []string{"usage:summary", "usage:day", "providers:list", "chatgpt:usage"}')
  edit(provider / 'signin.go', 'loginsSeenAt.Store(0)\n\tforgetAccountCaches()\n\treturn using, nil', 'iosUsageChanged(l.Agent, l.User)\n\tloginsSeenAt.Store(0)\n\tforgetAccountCaches()\n\treturn using, nil')
  edit(provider / 'chatgpt_api.go', 'user = l.User // another workspace', 'iosUsageChanged(l.Agent, l.User)\n\tuser = l.User // another workspace')
  edit(gui / 'pluginpage.go', 'v, err := pageRead(in.Read, in.Params)', 'if in.Read == "chatgpt:usage" { http.Error(rw, "DENIED", http.StatusForbidden); return }\n\tv, err := pageRead(in.Read, in.Params)')
  with (gui / 'pluginpage.go').open('a') as file:
    file.write('\nfunc IOSUsageFrame(root string) string { return pluginPagePrefix + pageToken(root) + "/index.html" }\n')
  with (bridge / 'plugins.go').open('a') as file:
    file.write('\n//export MagpieWebsiteAccounts\n' + '''func MagpieWebsiteAccounts(frame *C.char, list C.int) (result *C.char) {
    defer func(){ if recover()!=nil { result=nil } }()
    path,err := boundedIOSCString(frame,128,"page")
    if err != nil || !runtimeLock.TryLock() { return nil }
    live := runtimeWeb != nil && runtimeRoot != ""
    runtimeLock.Unlock()
    if !live { return nil }
    data := usageRoster(path, list == 1)
    if data == "" { return nil }
    return C.CString(data)
}
''')
  child: Path = gui / 'pagebridge.js'
  parent: Path = gui / 'assets/pluginpages.js'
  edit(child, 'context, service, visible, ...theme', 'context, service, visible, chatgptUsageVersion, ...theme')
  edit(child, '    api.context = context || {};', (source / 'usage_frame.js').read_text() + '    api.context = context || {};')
  edit(parent, '  async function answer(p, m) {', (source / 'usage_parent.js').read_text() + '  async function answer(p, m) {')
  edit(parent, 'return { ...theme(), context: p.context || {},', '''let chatgptUsageVersion = 0
        if (usageHost && usagePage(p)) {
          try { chatgptUsageVersion = (await usageCall(p,{v:2,op:'supports'})).v === 2 ? 2 : 0 } catch {}
        }
        return { ...theme(), chatgptUsageVersion, context: p.context || {},''')
  edit(parent, '    const src = ev.source;', '''    if (m.method === 'usage.v2') {
      const port = ev.ports[0]
      if (!port) return
      try {
        if (!p.hello || !m.params || m.params.v !== 2 || !['list','read','open','site'].includes(m.params.op)) throw Error('DENIED')
        port.postMessage(await usageCall(p,m.params))
      } catch { port.postMessage({v:2,error:'DENIED'}) }
      finally { port.close() }
      return
    }
    const src = ev.source;''')
  edit(parent, '    seen(p, false);', '''    seen(p, false);
    if (usageHost && usagePage(p)) {
      usageHost.postMessage({page:p.entry.url,request:{v:2,op:'hide'}}).catch(() => {})
    }''')
