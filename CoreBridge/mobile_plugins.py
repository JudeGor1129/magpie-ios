from pathlib import Path
import json


def apply(root: Path) -> None:
  overlay: Path = Path(__file__).parent / 'overlay'
  plugins: Path = root / 'internal/plugin'
  gui: Path = root / 'internal/gui'

  def edit(path: Path, old: str, new: str, end: str = '') -> None:
    text: str = path.read_text()
    if text.count(old) != 1:
      raise RuntimeError(f'{path} mismatch: {old[:80]}')
    if end:
      start: int = text.index(old)
      old = text[start:text.index(end, start + len(old))]
    path.write_text(text.replace(old, new))

  with (root / 'go.mod').open('a') as file:
    file.write('\nrequire github.com/evanw/esbuild v0.25.5\n')
  with (root / 'go.sum').open('a') as file:
    file.write('\ngithub.com/evanw/esbuild v0.25.5 h1:E+JpeY5S/1LFmnX1vtuZqUKT7qDVcfXdhzMhM3uIKFs=\ngithub.com/evanw/esbuild v0.25.5/go.mod h1:D2vIQZqV/vIf/VRHtViaUtViZmG7o+kKmlBfVQuRi48=\n')
  with (root / 'go.mod').open('a') as file:
    file.write('require github.com/andybalholm/brotli v1.1.1\n')
  with (root / 'go.sum').open('a') as file:
    file.write('github.com/andybalholm/brotli v1.1.1 h1:PR2pgnyFznKEugtsUo0xLdDop5SKXd5Qf5ysW+7XdTA=\ngithub.com/andybalholm/brotli v1.1.1/go.mod h1:05ib4cKhjx3OQYUY22hTVd34Bc8upXjOLL2rKwwZBoA=\n')
  for file in overlay.glob('mobile_*.go'):
    if file.name in {'mobile_host.go','mobile_library.go','mobile_login.go','mobile_node_zip_test.go'}:
      continue
    destination: Path = gui if '_gui' in file.name else plugins
    (destination / file.name).write_bytes(file.read_bytes())
  from mobile_usage import apply as wire_usage
  wire_usage(root, edit)
  wrapper: str = json.dumps((overlay / 'bun_compat.js').read_text(), ensure_ascii=False)
  (plugins / 'mobile_host.go').write_text((overlay / 'mobile_host.go').read_text() + '\nconst mobileWrapper = ' + wrapper + '\n')
  edit(plugins / 'mobile_provider.go', 'if _, only := Middleware(spec); only {', 'if w, only := Window(spec); w != nil && (only || w.Page != nil && w.Page.Service != nil) { return "", false }\n\tif _, only := Middleware(spec); only {')
  pages = gui / 'pluginpage.go'
  edit(pages, 'if strings.HasPrefix(rel, pageServicePath) {', 'if page != nil && page.service != nil && mobilePageService(rw, r, page, rel) { return }\n\tif strings.HasPrefix(rel, pageServicePath) {')
  edit(pages, 'if hosted && rel == entry {', 'if hosted && rel == entry && !mobilePageInstalled(dir) {')
  edit(pages, 'if web && out[i].servicePort() > 0 {', 'if (web || mobilePageInstalled(out[i].dir)) && out[i].servicePort() > 0 {')
  edit(plugins / 'providers.go', 'ctx.Err() == nil && (Running() || HasBun())', 'ctx.Err() == nil && (HasMobileBundle() || Running() || HasBun())')
  edit(root / 'internal/provider/plugin_relist.go', '!plugin.Running() && !plugin.HasBun()', '!plugin.HasMobileBundle() && !plugin.Running() && !plugin.HasBun()')
  for signature, cleanup in [('func EndHosts() {','iosWorkerState(true)'),('func RestartFor(specs ...string) {','iosStopWorkers(specs...)')]:
    edit(plugins / 'host.go', signature, signature + '\n\t' + cleanup)
  gateway: Path = plugins / 'gateway.go'
  edit(gateway, '\n\t"sync"\n', '\n')
  edit(gateway, '\n\t"context"\n', '\n')
  edit(gateway, '\tfor _, e := range Load().Plugins {\n\t\tif !e.Off && Gateway(Target(e.Spec)) != "" {', """  catalog,_ := IOSActiveCatalog()
  for _, e := range catalog.Entries {
    if root:=catalog.Resolve(e.Spec); root!="" && Gateway(root)!="" {""")
  edit(gateway, '// GatewayStates asks', '', '// HasGateway avoids')
  edit(gateway, '// GatewayRun belongs', '', '// SignInEvent is')
  source: str = gateway.read_text()
  gateway.write_text(source[:source.index('// GatewaySignIn hands')])
  edit(plugins / 'agent.go', 'if Gateway(target) != "" {', 'if mobileFile(target) { return true }\n\tif Gateway(target) != "" {')
  edit(plugins / 'host.go', 'func Plugins(ctx context.Context) ([]Loaded, error) {', 'func Plugins(ctx context.Context) ([]Loaded, error) {\n\treturn mobilePlugins(ctx)', '\n}')
  edit(plugins / 'store.go', 'func Target(spec string) string {\n\tif IsPath(spec) {\n\t\tp := strings.TrimPrefix(spec, "file://")\n\t\tif abs, err := filepath.Abs(p); err == nil {\n\t\t\treturn abs\n\t\t}\n\t\treturn p\n\t}\n\treturn filepath.Join(Dir(), "node_modules", filepath.FromSlash(Name(spec)))\n}', 'func Target(spec string) string {\n\tif IsPath(spec) {\n\t\tp := strings.TrimPrefix(spec, "file://")\n\t\tif abs, err := filepath.Abs(p); err == nil {\n\t\t\treturn abs\n\t\t}\n\t\treturn p\n\t}\n\tif target, ok := IOSPackageTarget(spec); ok { return target }\n\treturn filepath.Join(Dir(), "node_modules", filepath.FromSlash(Name(spec)))\n}')
  edit(plugins / 'store.go', '''func Name(spec string) string {
	if IsPath(spec) {
		return spec
	}
	if IsGit(spec) {
		spec = WithoutUser(spec)
''', '''func Name(spec string) string {
	if IsPath(spec) {
		return spec
	}
	if IsGit(spec) {
		if name := IOSGitPackageName(spec); name != "" { return name }
		spec = WithoutUser(spec)
''')
  signature: str = 'func install(ctx context.Context, spec string) error {'
  edit(plugins / 'store.go', signature, signature + '\n\tif os.Getenv("MAGPIE_IOS_GATEWAY") == "1" && !IsPath(spec) { return IOSInstallNPM(ctx, spec) }')
  edit(plugins / 'gitrev.go', 'func GitCommit(spec string) string {', 'func GitCommit(spec string) string {\n\tif commit := IOSGitPackageCommit(spec); commit != "" { return commit }')
  edit(plugins / 'store.go', 'func reinstall(ctx context.Context, spec string) error {', 'func reinstall(ctx context.Context, spec string) error {\n\tif os.Getenv("MAGPIE_IOS_GATEWAY") == "1" && IsGit(spec) { return IOSInstallNPM(ctx, spec) }')
  edit(plugins / 'store.go', '''\tif !IsPath(e.Spec) {
		// another entry of the same package (a folder's spec aside) still
		// needs it
		if bun, err := Bun(ctx); err == nil && !slices.ContainsFunc(l.Plugins, func(x Entry) bool { return !IsPath(x.Spec) && Name(x.Spec) == Name(e.Spec) }) {
			_ = removeDep(ctx, bun, Name(e.Spec))
		}
	}
''', '''\tif !IsPath(e.Spec) && !slices.ContainsFunc(l.Plugins, func(x Entry) bool { return !IsPath(x.Spec) && Name(x.Spec) == Name(e.Spec) }) {
		if _, mobile := IOSPackageTarget(e.Spec); mobile {
			if err := RemoveIOSPackage(e.Spec); err != nil {
				return err
			}
		} else if bun, err := Bun(ctx); err == nil {
			_ = removeDep(ctx, bun, Name(e.Spec))
		}
	}
''')
  edit(plugins / 'host.go', 'func callWithTimeout(ctx context.Context, method string, params, out any, timeout time.Duration) error {', 'func callWithTimeout(ctx context.Context, method string, params, out any, timeout time.Duration) error {\n\treturn mobileCallWithTimeout(ctx, method, params, out, timeout)', '\n}')
  edit(plugins / 'host.go', 'func Fetch(ctx context.Context, r FetchRequest) (*http.Response, error) {', 'func Fetch(ctx context.Context, r FetchRequest) (*http.Response, error) {\n\treturn mobileFetch(ctx, r)', '\n}')
  edit(plugins / 'tools.go', 'func RunTool(ctx context.Context, spec, name string, args json.RawMessage, agent string) (ToolAnswer, error) {', 'func RunTool(ctx context.Context, spec, name string, args json.RawMessage, agent string) (ToolAnswer, error) {\n\treturn mobileRunTool(ctx, spec, name, args, agent)', '\n}')
  for file, symbol in [('bun.go', 'Bun'), ('bunready.go', 'hostBun')]:
    sig: str = f'func {symbol}(ctx context.Context) (string, error) {{'
    edit(plugins / file, sig, sig + '\n\tif os.Getenv("MAGPIE_IOS_GATEWAY") == "1" { return "", fmt.Errorf("此插件依赖桌面 Bun 进程") }')
  mid: Path = root / 'internal/middleware/middleware.go'
  edit(mid, 'func compile(e plugin.Entry, file string) (*mw, error) {', '''func ValidateMobile(file string) error {
  _, err := compile(plugin.Entry{Spec:file}, file)
  return err
}

func compile(e plugin.Entry, file string) (*mw, error) {''')
  edit(mid, 'moejs.NewRuntime(moejs.Options{})', 'moejs.NewRuntime(moejs.Options{MemoryLimit:32 << 20, DisableDynamicCode:true})')
  edit(gui / 'plugins.go', 'if len(l.Plugins) > 0 && (plugin.Running() || plugin.HasBun()) {', 'if len(l.Plugins) > 0 {')
  edit(gui / 'plugins.go', 'func pluginRoutes(mux *http.ServeMux, w Windows) {', '''func pluginRoutes(mux *http.ServeMux, w Windows) {
  mux.HandleFunc("POST /api/plugins/try-tool", func(rw http.ResponseWriter, r *http.Request) {
    if !mobileLibraryLocal(rw, r) { return }
    var input struct { Spec, Name string; Args json.RawMessage }
    if err := json.NewDecoder(http.MaxBytesReader(rw, r.Body, 64<<10)).Decode(&input); err != nil {
      fail(rw, errors.New("请输入 JSON 参数"))
      return
    }
    answer, err := plugin.RunTool(r.Context(), input.Spec, input.Name, input.Args, "Magpie iOS")
    if err != nil { fail(rw, err); return }
    writeJSON(rw, answer)
  })''')
  assets: Path = gui / 'assets'
  marker: str = 'document.getElementById("magpie-ios-native-shell")'
  edit(assets / 'app.js', 'async function show(v) {', f'async function show(v) {{\n  if (v === "agents" && {marker}) v = "providers";')
  edit(assets / 'start.js', '  const asked = params.get("view");', f'  const asked = params.get("view");\n  if ({marker} && (!asked || asked === "agents")) return "providers";')
  edit(assets / 'plugins.js', '  let query = "";', f'  if ({marker}) tab = "installed";\n  let query = "";')
  line: str = '    if (e.tools?.length && !e.off && !ask) who.append(toolsLine(e.tools, e));'
  edit(assets / 'plugins.js', line, line + '\n' + (overlay / 'try_tool.js').read_text())

  edit(plugins / 'store.go', '\tleaveUsersOut(&l)\n\tpluginsList.path', '''\tleaveUsersOut(&l)
  if os.Getenv("MAGPIE_IOS_GATEWAY") == "1" {
    for i, e := range l.Plugins {
      if IsPath(e.Spec) { l.Plugins[i].Spec = iosCurrentBundle(e.Spec) }
    }
  }
  pluginsList.path''')
  edit(pages, 'func windowParts() (pages []pluginPage, panels []pluginPanel) {', '''func windowParts() ([]pluginPage, []pluginPanel) {
  pages, panels, _, _ := iosWindowParts()
  return pages, panels
}

func iosWindowParts() (pages []pluginPage, panels []pluginPanel, partial bool, failure error) {''')
  edit(pages, '\tfor _, e := range plugin.Load().Plugins {\n\t\tif e.Off {\n\t\t\tcontinue\n\t\t}\n\t\tw, only := plugin.Window(plugin.Target(e.Spec))', '''  catalog,err := plugin.IOSActiveCatalog()
  if err!=nil {return nil,nil,false,err}
  for _,e:=range catalog.Entries {
    root:=catalog.Resolve(e.Spec)
    if root=="" {continue}
    w,only:=plugin.Window(root)''')
  edit(pages, '\treturn pages, panels\n}', '\treturn pages, panels, catalog.Incomplete, nil\n}')
  edit(pages, '\t\tout := pluginPages()', '''    out,panels,partial,err:=iosWindowParts()
    if err!=nil { http.Error(rw,"plugin catalog unavailable",http.StatusServiceUnavailable);return }''')
  edit(pages, '\t\t_, out := windowParts()', '''    _,out,_,err:=iosWindowParts()
    if err!=nil { http.Error(rw,"plugin catalog unavailable",http.StatusServiceUnavailable);return }''')
  edit(pages, '\t\tname := plugin.PackageName(e.Spec)', '\t\tname := plugin.PackageName(root)')
  edit(pages, 'p.Title = cmp.Or(plugin.InstalledName(e.Spec), plugin.ShortName(name))\n\t\t\t}\n\t\t\tif spec.Icon', 'p.Title = cmp.Or(plugin.InstalledName(root), plugin.ShortName(name))\n\t\t\t}\n\t\t\tif spec.Icon')
  edit(pages, 'p.Title = cmp.Or(plugin.InstalledName(e.Spec), plugin.ShortName(name))\n\t\t\t}\n\t\t\tif p.Slot', 'p.Title = cmp.Or(plugin.InstalledName(root), plugin.ShortName(name))\n\t\t\t}\n\t\t\tif p.Slot')
  edit(pages, '\t\twriteJSON(rw, out)\n\t})\n\tmux.HandleFunc("POST /api/plugin-pages/arrange",', """    if r.URL.Query().Get("catalog")=="1" {
      if panels==nil {panels=[]pluginPanel{}}
      rw.Header().Set("Cache-Control","no-store")
      writeJSON(rw,map[string]any{"version":1,"pages":out,"panels":panels,"incomplete":partial})
      return
    }
    writeJSON(rw,out)
  })
  mux.HandleFunc("POST /api/plugin-pages/arrange",""")
  asset: Path = gui / 'assets/pluginpages.js'
  edit(asset, '  async function load() {\n    loadPanels();', (overlay / 'catalog.js').read_text() + '  function applyPages(list) {\n', '    const nav = $("#nav");')
  edit(asset, '    const m = ev.data;', """    const m = ev.data;
    if (!current && m?.magpie === 1 && typeof m.method === 'string' && !['size','error','theme','hello'].includes(m.method)) {
      if (m.method === 'usage.v2') {
        const port = ev.ports[0]
        if (port) {
          try { port.postMessage({v:2,error:'DENIED'}) } finally { port.close() }
        }
      } else post(ev.source,{id:m.id,error:'Plugin catalog unavailable'})
      return
    }""")
  edit(asset, '    if (!p) return undefined;', '    if (!current || !p || p.gone) return undefined;')
  edit(asset, '  magpie.actions = (menu, context) => {', '  magpie.actions = (menu, context) => {\n    if (!current) return []')
  edit(asset, '  async function loadPanels() {', '  function applyPanels(list) {\n', '    panelList = list;')
  edit(asset, '    for (const b of nav.querySelectorAll("button[data-plugin-page]")) if (!keys.has(b.dataset.view)) b.remove();', '''    const buttons = new Map()
    for (const button of nav.querySelectorAll('button[data-plugin-page]')) {
      const key = button.dataset.view
      if (keys.has(key)) buttons.set(key, button)
      else button.remove()
    }''')
  edit(asset, '      let b = nav.querySelector(`button[data-plugin-page][data-view="${e.key}"]`);', '      let b = buttons.get(e.key);')
  edit(gui / 'assets/plugins.js', '  async function refresh() {', '''  async function refresh() {
    window.dispatchEvent(new Event('magpie-plugin-change'))''')
  store: Path = plugins / 'store.go'
  edit(store, 'func LoadChecked() (List, error) {', '''func LoadChecked() (List, error) {
  if os.Getenv("MAGPIE_IOS_GATEWAY")=="1" {return LoadNow()}''')
  edit(store, 'var fields map[string]json.RawMessage', '''return checkedListBytes(b)
}

func checkedListBytes(b []byte) (List,error) {
  var fields map[string]json.RawMessage''')
  edit(store, 'func readList() (List, error) {', '''func readList() (List, error) {
  mobile:=os.Getenv("MAGPIE_IOS_GATEWAY")=="1"
  readListFile:=readListFile
  if mobile {
    readListFile=iosReadPluginList
  }''')
  edit(store, '\t_ = json.Unmarshal(b, &l)', '''  if mobile {
    l,err=checkedListBytes(b)
    if err!=nil {return List{},err}
  } else if err:=json.Unmarshal(b,&l); err!=nil {return List{},err}''')
  edit(assets / 'plugins.js', '    if (JSON.stringify([mine, providers?.plugins]) === was) return;', '''    if (JSON.stringify([mine, providers?.plugins]) === was) return;
    window.dispatchEvent(new Event('magpie-plugin-change'))''')
