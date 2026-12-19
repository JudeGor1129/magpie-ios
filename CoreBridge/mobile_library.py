from pathlib import Path


OVERLAY: Path = Path(__file__).resolve().parent / "overlay"


def patch(source: str, old: str, new: str, count: int = 1) -> str:
  if source.count(old) != count:
    raise RuntimeError(f"Unexpected pinned library source at {old[:80]}")
  return source.replace(old, new)


def apply(root: Path) -> None:
  gui: Path = root / "internal/gui"
  library: Path = root / "internal/library"
  assets: Path = gui / "assets/plugins/library"
  page: Path = assets / "client.js"
  content: str = page.read_text()

  def replace(old: str, new: str, count: int = 1) -> None:
    nonlocal content
    content = patch(content, old, new, count)

  def after(marker: str, addition: str, count: int = 1) -> None:
    replace(marker, marker + addition, count)

  after('      page = main;', '\n      if (phone.active()) page.classList.add("ios-library");')
  after('  function allTabs(n = () => "") {', '\n    if (phone.active()) return phone.tabs(n);')
  replace('let on = tabsAgentless() &&', 'let on = !phone.active() && tabsAgentless() &&')
  replace('if (agentless() && (!tabPicked', 'if (!phone.active() && agentless() && (!tabPicked')
  replace('else if (tab === "pi" && !hasPi())', 'else if (!phone.active() && tab === "pi" && !hasPi())')
  replace('else if (tab === "omp" && !hasOmp())', 'else if (!phone.active() && tab === "omp" && !hasOmp())')
  replace('const agentless = () => !!lib && (gatewayPage()', 'const agentless = () => !!lib && (phone.active() || gatewayPage()')
  replace('const shownAgents = () => gatewayPage() ?', 'const shownAgents = () => phone.active() || gatewayPage() ?')
  replace('acts.append(more, back);', 'if (phone.active()) phone.header(acts); else acts.append(more, back);')
  replace('else if (tab === "instructions") renderInstructions(body);', 'else if (phone.active()) phone.renderBody(body);\n    else if (tab === "instructions") renderInstructions(body);')
  after('  function pathLink(p) {', '\n    if (phone.active()) return el("span", "note", "已关联文件");')
  after('  function browse(u) {', ' if (phone.active()) return phone.browse(u);')
  after('  function installWhere(s, redraw) {', '\n    if (phone.active()) return null;')
  replace('row.append(nm, link, button(t("Cancel"), "", cancel),', 'row.append(nm, ...(phone.active() ? [] : [link]), button(t("Cancel"), "", cancel),')
  after('      acts.prepend(share);\n    }\n    if (acts.childElementCount) det.append(acts);', '\n    if (phone.active()) { phone.actions(acts, "instructions", () => ({ name: setName(x), text: ta.value })); if (!acts.parentElement) det.append(acts); }')
  after('    const acts = el("div", "lib-acts");\n    if (m) {', '\n      if (phone.active()) phone.actions(acts, "memory", () => ({ name: "memory", text: ta.value }));')
  replace('where.append(pathLink(cur.path));', 'if (phone.active()) phone.actions(where, "skills", () => ({ name: s.name, file: cur.file, text: cur.text })); else where.append(pathLink(cur.path));')
  replace('body.append(commandFind());', 'if (!phone.active()) body.append(commandFind());')
  replace('if (s?.path) {', 'if (s?.path && !phone.active()) {')
  replace('inner.append(...field(t("Keep in a file of your own"), own,', 'if (!phone.active()) inner.append(...field(t("Keep in a file of your own"), own,')
  replace('ed.append(...field(t("Agents"), agentsBox));', 'if (!phone.active() || agentsBox.childElementCount || shownAgents().length || remoteAgents().length && tab === "mcp") ed.append(...field(t("Agents"), agentsBox));', 10)
  replace('ed.append(...field(t("Agents"), agentsBox), err);', 'if (!phone.active()) ed.append(...field(t("Agents"), agentsBox));\n    ed.append(err);')
  replace('"sub mono lib-envval", v.value);\n    val.title = v.value;', '"sub mono lib-envval", phone.active() ? "••••••" : v.value);\n    if (!phone.active()) val.title = v.value;')
  after('    val.classList.add("mono");\n    ed.append(...field(t("Value"), val));', '\n    if (phone.active()) { val.type = "password"; val.autocomplete = "off"; }')
  replace('"sub mono lib-hookcmd", h.command);\n    cmd.title = h.command;', '"sub mono lib-hookcmd", phone.active() ? "命令模板" : h.command);\n    if (!phone.active()) cmd.title = h.command;')
  for kind, cls in [('env', 'env'), ('hooks', 'hook'), ('commands', 'command'), ('subagents', 'subagent'), ('rules', 'rule')]:
    after(f'    const ed = el("div", "editor lib-editor lib-{cls}edit");', f'\n    if (phone.active()) phone.editor(ed, "{kind}", d);')
  replace('    if (p.description) ed.append(el("p", "lib-subagentdesc", p.description));', '    if (phone.active()) phone.actions(ed, "plugins", () => p);\n    if (p.description) ed.append(el("p", "lib-subagentdesc", p.description));')
  for placeholder, count in [('owner/repo, a GitHub or GitLab link, any git repository\'s address, or a folder on this computer', 2), ('owner/repo, a git address, or a folder with a plugin or a marketplace.json', 1)]:
    replace(f'inp.placeholder = t("{placeholder}");', f'inp.placeholder = phone.active() ? "GitHub · owner/repo" : t("{placeholder}");', count)
  after('      const src = inp.value.trim();', '\n      if (phone.active() && src && !phone.repository(src)) return status("请使用 GitHub 仓库名或公开链接", "err");', 3)
  replace('const d = prefill || (s ? structuredClone(s) : { name: "", transport: "stdio",', 'const d = prefill || (s ? structuredClone(s) : { name: "", transport: phone.active() ? "http" : "stdio",')
  replace('const kindOf = () => segs([["stdio", t("Command")],', 'const kindOf = () => segs([...(phone.active() && s?.transport !== "stdio" ? [] : [["stdio", t("Command")]]),')
  after('    if (!s) head.append(el("span", "note", t("or paste its JSON anywhere here")));', '\n    if (phone.active()) phone.actions(ed, "mcp", () => d);')
  after('        jsonBad = !found?.length ? t("This isn\'t an MCP server\'s JSON") : found.length > 1 ? t("Only one server here; paste several outside this box to add them") : "";', '\n        if (phone.active() && !jsonBad && !remote(found[0]) && s?.transport !== "stdio") jsonBad = "本机仅添加 HTTP 或 SSE 服务";')
  replace('    const send = async () => {\n      const body = { old: s ? s.name : "", server:', '    const send = async () => {\n      if (phone.active() && !remote(d) && s?.transport !== "stdio") throw Error("本机仅添加 HTTP 或 SSE 服务");\n      const body = { old: s ? s.name : "", server:')
  after('      const found = serversIn(text);', '\n      if (phone.active() && found?.some((x) => !remote(x))) { e.preventDefault(); err.textContent = "请仅粘贴 HTTP 或 SSE 服务"; return; }')
  replace('    who.append(nm, healthEl(s.name));', '    who.append(nm, phone.active() && !remote(s) ? tag("桌面配置") : healthEl(s.name));')
  after('  function serverLine(s) {', '\n    if (phone.active()) return phone.address(s);')
  after('  async function checkHealth(list, fresh, look, quiet, ask) {', '\n    if (phone.active()) list = list.filter(remote);')
  replace('if (s.name === "magpie-browser" && !s.agents?.length)', 'if (!phone.active() && s.name === "magpie-browser" && !s.agents?.length)')
  replace('      m.custom = r.custom || null;', '      m.custom = phone.active() && r.custom && !remote(r.custom) ? null : r.custom || null;')
  replace('      m.items = r.items || [];', '      m.items = phone.active() && kind === "mcp" ? (r.items || []).filter(remote) : r.items || [];')
  replace('else if (kind === "pi" && q && m.direct) grid.append(piCard(m.direct));', 'else if (kind === "pi" && q && m.direct) grid.append(cardOf("pi", m.direct));')
  replace('kind === "pi" ? piCard(x)', 'kind === "pi" ? (phone.active() ? phone.packageCard(x) : piCard(x))')
  after('  function openLib(content) {', '\n    content.classList.toggle("ios-library-dialog", phone.active());')
  after('magpie.plugin("library", (ctx) => {', '\n' + (OVERLAY / 'mobile_library.js').read_text())
  page.write_text(content)
  css: Path = assets / "library.css"
  css.write_text(css.read_text() + "\n" + (OVERLAY / "mobile_library.css").read_text())

  routes: Path = gui / "library.go"
  marker: str = 'func libraryRoutes(mux *http.ServeMux, w Windows) {'
  routes.write_text(patch(routes.read_text(), marker, marker + '\n\tmobileLibraryRoutes(mux)'))
  skills: Path = library / "skills.go"
  create: str = 'func createSkill(name, description string, agents []string, body string, files map[string]string) (*Result, error) {'
  go: str = patch(skills.read_text(), create, create + '''
  return createSkillWithText(name, description, agents, body, files, "")
}

func createSkillWithText(name, description string, agents []string, body string, files map[string]string, raw string) (*Result, error) {''')
  marker = r'text := "---\n" + string(head) + "---\n\n# " + name + "\n\n" + body'
  skills.write_text(patch(go, marker, marker + '\n    if raw != "" { text = raw }'))
  for target, name in [(gui, 'mobile_library.go'), (library, 'library_skill.go'), (library, 'library_skill_test.go'), (gui, 'library_mobile_test.go')]:
    (target / name).write_text((OVERLAY / name).read_text())
