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
  for filename in ('mobile_worker.go', 'mobile_worker_test.go', 'mobile_workbuddy_test.go', 'mobile_zlib.go', 'mobile_zlib_test.go'):
    (plugins / filename).write_text((overlay / filename).read_text())
  wrapper: str = json.dumps((overlay / 'bun_compat.js').read_text(), ensure_ascii=False)
  (plugins / 'mobile_host.go').write_text((overlay / 'mobile_host.go').read_text() + '\nconst mobileWrapper = ' + wrapper + '\n')
  (plugins / 'mobile_hooks.go').write_text((overlay / 'mobile_hooks.go').read_text())
  (plugins / 'mobile_provider.go').write_text((overlay / 'mobile_provider.go').read_text())
  (plugins / 'mobile_install.go').write_text((overlay / 'mobile_install.go').read_text())
  (plugins / 'mobile_provider_test.go').write_text((overlay / 'mobile_provider_test.go').read_text())
  (plugins / 'mobile_runtime_test.go').write_text((overlay / 'mobile_runtime_test.go').read_text())
  (plugins / 'mobile_install_test.go').write_text((overlay / 'mobile_install_test.go').read_text())
  (plugins / 'mobile_git_test.go').write_text((overlay / 'mobile_git_test.go').read_text())
  (plugins / 'mobile_discovery_test.go').write_text((overlay / 'mobile_discovery_test.go').read_text())
  (gui / 'mobile_market_gui_test.go').write_text((overlay / 'mobile_market_gui_test.go').read_text())
  for filename in ('mobile_pages.go', 'mobile_pages_test.go', 'mobile_pages_gui.go', 'mobile_pages_gui_test.go'):
    destination = gui if '_gui' in filename else plugins
    (destination / filename).write_text((overlay / filename).read_text())
  edit(plugins / 'mobile_provider.go', 'if _, only := Middleware(spec); only {', 'if w, only := Window(spec); w != nil && (only || w.Page != nil && w.Page.Service != nil) { return "", false }\n\tif _, only := Middleware(spec); only {')
  hooks = plugins / 'mobile_hooks.go'
  for source, replacement in [('!mobileFile(e.Spec) || MobileKind(e.Spec) != "hooks"', 'iosPageHook(e.Spec) == ""'), ('mobileOpen(ctx, e.Spec)', 'mobileOpen(ctx, iosPageHook(e.Spec))'), ('mobileOpen(deadline, e.Spec)', 'mobileOpen(deadline, iosPageHook(e.Spec))')]:
    hooks.write_text(hooks.read_text().replace(source, replacement))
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
