  const phone = (() => {
    const active = () => globalThis.location?.hostname === "127.0.0.1" && !!globalThis.document?.getElementById("magpie-ios-native-shell");
    const sections = {
      instructions: "指令", memory: "记忆", mcp: "MCP 服务", skills: "技能", hooks: "钩子", env: "环境变量",
      subagents: "子智能体", commands: "斜杠命令", rules: "规则", plugins: "Claude 插件",
      rtk: "RTK · 精简日志", bili: "billion-context · 分段", ctxmode: "context-mode · 检索", pi: "Pi 包", omp: "omp 插件"
    };
    const hints = {
      instructions: "点开指令集即可编辑。可将正文复制到对话，或保存为 Markdown。",
      memory: "点开记忆可编辑、置顶或分享正文。导入的文字会先放进新草稿。",
      mcp: "可连接 HTTP 或 SSE 服务。桌面命令仅保留配置，导出会省略认证信息和网址路径。",
      skills: "打开技能可阅读、编辑和分享单个文件。可从文件导入 SKILL.md，也可从 GitHub 获取完整技能。",
      hooks: "编辑事件与命令模板。iPhone 不执行 Shell，导出只包含名称、事件、匹配条件和超时。",
      env: "变量值保存在资源库中，不会修改 iOS 系统环境。仅可复制或导出变量名。",
      subagents: "配置模型与提示词，复制提示词后可在对话中使用。",
      commands: "编辑命令模板，填入参数后复制到对话。",
      rules: "可将规则正文复制到对话，或导出含适用路径的规则文件。",
      plugins: "从 GitHub 或市场导入资源，查看包含的技能、钩子与命令。iPhone 不运行 Claude Code。"
    };
    const tabs = (count = () => "") => Object.entries(sections).map(([key, label]) => [key, label + count(key)]);
    const repository = (s) => /^(?:https:\/\/github\.com\/)?[\w.-]+\/[\w.-]+(?:\/(?:tree|blob)\/[\w./%-]+)?\/?$/i.test(s) && !s.includes("..");
    function openExternal(u) {
      try {
        const url = new URL(u);
        if (url.protocol === "https:" && !url.username && !url.password) {
          window.open(url.href, "_blank", "noopener,noreferrer");
          return;
        }
      } catch {}
      status("请使用 HTTPS 链接", "err");
    }
    function address(s) {
      if (!remote(s)) return "stdio";
      try {
        const u = new URL(s.url);
        if (["https:", "http:"].includes(u.protocol)) return u.origin;
      } catch {}
      return "";
    }
    function header(acts) {
      if (!lib || !hints[tab] || libMkt[tab]?.open) return;
      const kind = tab;
      acts.append(fileButton(kind, (text, name) => receive(kind, text, name)));
    }
    function renderBody(body) {
      page.classList.add("ios-library");
      body.dataset.iosKind = tab;
      if (tab === "pi" || tab === "omp") return packages(body, tab);
      if (tab === "rtk" || tab === "bili" || tab === "ctxmode") return textTool(body, tab);
      const renderers = {
        instructions: renderInstructions, memory: renderMemory, mcp: renderServers, skills: renderSkills,
        hooks: renderHooks, env: renderEnv, subagents: renderSubagents, commands: renderCommands,
        rules: renderRules, plugins: renderPlugins
      };
      renderers[tab](body);
      const first = body.querySelector(":scope > .lib-intro:not(.lib-follow, .lib-memreview)");
      if (first) first.textContent = hints[tab];
      else body.prepend(intro(hints[tab]));
      const empty = body.querySelector(".lib-empty");
      if (empty && ["hooks", "env", "rules", "subagents", "commands", "plugins"].includes(tab)) {
        const why = empty.querySelector(":scope > p");
        if (why) why.textContent = tab === "plugins" ? "导入插件清单，或搜索 GitHub 仓库和插件市场。" : "可从“文件”导入，也可手动添加。";
      }
    }
    function editor(ed, kind, draft) {
      const group = el("div", "lib-acts ios-library-actions");
      const args = kind === "commands" ? input("", "试填参数，用空格分隔") : null;
      if (args) {
        args.setAttribute("aria-label", "命令参数");
        args.autocomplete = "off";
        group.append(args);
      }
      actions(group, kind, () => draft, args);
      ed.append(group);
    }
    function actions(host, kind, source, args) {
      const controls = el("span", "lib-acts ios-library-actions");
      const label = kind === "env" ? "复制名称" : kind === "commands" ? "复制提示词" : kind === "mcp" ? "复制来源" : "复制";
      controls.append(button(label, "action", () => copyLocal(portable(kind, source(), args?.value).copy)),
        button("导出", "action", () => share(portable(kind, source()))));
      host.append(controls);
    }
    function packageCard(x) {
      const c = el("div", "mk-card ios-package");
      c.append(el("b", "mk-name", x.name), el("p", "mk-desc", x.description || x.version || ""));
      const foot = el("div", "mk-foot");
      const id = x.source || x.name;
      foot.append(button("复制包名", "action", () => copyLocal(id)));
      if (x.kind !== "git") foot.append(button("加入清单", "action", () => addPackage(id)));
      if (x.npm || x.homepage) foot.append(button("详情", "action", () => browse(x.npm || x.homepage)));
      c.append(foot);
      return c;
    }
    function fileButton(kind, accept, owner = null) {
      return button("导入", "ios-import", () => {
        const picker = el("input");
        picker.type = "file";
        picker.hidden = true;
        picker.accept = ".txt,.md,.markdown,.json,.log,text/plain,text/markdown,application/json";
        picker.oncancel = () => picker.remove();
        picker.onchange = async () => {
          const file = picker.files?.[0];
          picker.remove();
          if (!file) return;
          try {
            if (!file.size || file.size > 1048576) return status("请选择 1 MB 以内的非空文件", "err");
            const text = new TextDecoder("utf-8", { fatal: true }).decode(await file.arrayBuffer());
            if (!text.trim() || text.includes("\0")) throw Error();
            if (tab !== kind || page.hidden || (owner ? !owner.isConnected : modal)) return;
            await accept(text, file.name);
          } catch {
            status("导入失败，请检查 UTF-8 文件内容和格式", "err", 5000);
          }
        };
        document.body.append(picker);
        picker.click();
      });
    }
    async function copyLocal(text) {
      if (!text) return status("内容为空", "warn");
      try { await navigator.clipboard.writeText(text); }
      catch { if (!copyByCommand(text)) return status("请长按正文手动复制", "err"); }
      status("已复制", "ok");
    }
    function pathsOf(text) {
      return rulePaths(Array.isArray(text) ? text.join("\n") : text || "");
    }
    function portable(kind, d, args = "") {
      const name = d.name || kind;
      const json = (object, copy) => {
        const text = JSON.stringify(object, null, 2);
        return { name, ext: "json", text, copy: copy ?? text };
      };
      switch (kind) {
        case "env": return json({ name: d.name }, d.name || "");
        case "hooks": return json({ name, event: d.event, matcher: d.matcher, timeout: d.timeout });
        case "mcp": {
          const origin = address(d);
          return json({ name, transport: d.transport, ...(remote(d) ? { url: origin } : {}) }, remote(d) ? origin : d.name);
        }
        case "commands": {
          const words = args.trim().split(/\s+/);
          const preview = args.trim() ? d.prompt.replace(/\$ARGUMENTS\b|\$([1-9]\d*)\b/g, (whole, index) => index ? words[Number(index) - 1] || "" : args.trim()) : d.prompt;
          return json({ name, description: d.description, prompt: d.prompt }, preview);
        }
        case "subagents": return json({ name, description: d.description, prompt: d.prompt, model: d.model, effort: d.effort, skills: d.skills, mcp: d.mcp }, d.prompt);
        case "rules": return json({ name, paths: pathsOf(d.paths), body: d.body }, d.body);
        case "plugins": {
          const summary = { name, version: d.version, description: d.description };
          for (const key of ["skills", "mcp", "hooks", "subagents", "commands"]) summary[key] = (d[key] || []).map((x) => typeof x === "string" ? x : x.name).filter(Boolean);
          if (d.source && repository(d.source)) summary.source = d.source;
          return json(summary);
        }
        default: return { name: d.file?.split("/").pop()?.replace(/\.[^.]+$/, "") || name, ext: !d.file || /\.md$/i.test(d.file) ? "md" : "txt", text: d.text, copy: d.text };
      }
    }
    async function share({ name, ext, text }) {
      if (!text) return status("内容为空", "warn");
      const safe = String(name).replace(/[^\p{L}\p{N}_-]+/gu, "-").slice(0, 80) || "magpie";
      const filename = safe + "." + ext;
      const file = new File([text], filename, { type: ext === "json" ? "application/json" : "text/plain" });
      if (file.size > 2097152) return status("文件超过 2 MB，请先分段", "err");
      try {
        if (navigator.canShare?.({ files: [file] })) {
          await navigator.share({ files: [file] });
          return;
        }
      } catch (e) { if (e.name === "AbortError") return; }
      const form = el("form");
      form.method = "POST";
      form.action = "api/library/device/share";
      form.hidden = true;
      for (const [key, value] of Object.entries({ filename, text: JSON.stringify(text) })) {
        const item = el("input");
        item.type = "hidden";
        item.name = key;
        item.value = value;
        form.append(item);
      }
      document.body.append(form);
      form.submit();
      form.remove();
    }
    const drafts = {};
    function panel(body, message) {
      body.append(intro(message));
      const box = el("div", "list lib-card ios-tool");
      const area = el("textarea", "lib-text ios-tool-text");
      area.rows = 8;
      area.spellcheck = false;
      area.autocomplete = "off";
      area.setAttribute("aria-label", sections[tab]);
      const controls = el("div", "lib-acts ios-library-actions");
      box.append(area, controls);
      body.append(box);
      return { area, controls, box };
    }
    let addPackage = () => {};
    async function packages(body, kind) {
      const { area, controls, box } = panel(body, "在 iPhone 保存要使用的包清单，每行一个包名。不会在本机运行插件。");
      const path = "library/device/packages/" + kind;
      area.disabled = true;
      area.placeholder = kind === "pi" ? "npm:包名@版本" : "包名 或 插件名@市场";
      let previous;
      try { previous = await api(path); if (!Array.isArray(previous)) throw Error(); }
      catch { controls.append(button("重试读取", "action", render)); return; }
      if (!box.isConnected) return;
      area.disabled = false;
      area.value = drafts[kind] ?? previous.join("\n");
      area.oninput = () => { drafts[kind] = area.value; };
      const items = () => [...new Set(area.value.split(/\r?\n/).map((x) => x.trim()).filter(Boolean))];
      const add = (names) => {
        area.value = [...new Set([...items(), ...names])].join("\n");
        area.oninput();
        status("已加入草稿，请保存清单", "ok");
      };
      if (kind === "pi") addPackage = (name) => add([name]);
      controls.append(fileButton(kind, (text) => {
        const list = /^\s*\[/.test(text) ? JSON.parse(text) : text.split(/\r?\n/);
        if (!Array.isArray(list) || list.some((x) => typeof x !== "string")) throw Error();
        add(list);
      }, box), button("复制", "action", () => copyLocal(area.value)), button("导出", "action", () => share({ name: kind, ext: "txt", text: area.value })),
        button("保存清单", "primary", async (_, b) => {
          const next = items();
          if (previous.length && !next.length && !confirm("清空这份本机清单？")) return;
          b.disabled = true;
          try {
            previous = await api(path, { previous, items: next });
            if (JSON.stringify(items()) === JSON.stringify(next)) delete drafts[kind];
            status("清单已保存", "ok");
          } catch { status("无法保存，请检查包名或重新打开清单", "err"); }
          finally { b.disabled = false; }
        }));
      if (kind === "pi") body.append(discover("pi"));
    }
    function textTool(body, kind) {
      const { area, controls, box } = panel(body, "本机文本工具，处理粘贴或导入的内容，不启动桌面程序。结果可复制或导出。");
      const query = input("", "检索关键词");
      query.setAttribute("aria-label", "检索关键词");
      area.placeholder = "粘贴文字或导入文件";
      area.value = drafts[kind] || "";
      const out = el("textarea", "lib-text ios-tool-output");
      out.readOnly = true;
      out.rows = 8;
      out.setAttribute("aria-label", "处理结果");
      let parts = [], index = 0;
      const note = el("div", "note");
      note.setAttribute("role", "status");
      const display = () => {
        out.value = parts[index] || "";
        note.textContent = parts.length ? `${index + 1} / ${parts.length} · ${out.value.length} 字符` : "暂无结果";
      };
      const run = () => {
        const text = area.value;
        if (kind === "rtk") parts = [[...new Set(text.split("\n").map((s) => s.trimEnd()).filter(Boolean))].join("\n")];
        else if (kind === "bili") parts = text.match(/[\s\S]{1,4000}/gu) || [];
        else {
          const q = query.value.trim().toLowerCase();
          if (!q) return status("请输入检索关键词", "warn");
          parts = [text.split("\n").filter((s) => s.toLowerCase().includes(q)).join("\n")];
        }
        index = 0;
        display();
      };
      area.oninput = () => { drafts[kind] = area.value; parts = []; display(); };
      if (kind === "ctxmode") box.insertBefore(query, controls);
      controls.append(fileButton(kind, (text) => { area.value = text; area.oninput(); }, box), button(({ rtk: "去重并清理空行", bili: "每 4000 字分段", ctxmode: "查找匹配行" })[kind], "primary", run));
      if (kind === "bili") controls.append(button("上一段", "action", () => { if (index > 0) { index--; display(); } }), button("下一段", "action", () => { if (index + 1 < parts.length) { index++; display(); } }));
      const bar = el("div", "lib-acts");
      bar.append(button("复制结果", "action", () => copyLocal(out.value)), button("导出结果", "action", () => share({ name: kind + "-" + (index + 1), ext: "txt", text: out.value })));
      box.append(note, out, bar);
    }
    async function receive(kind, text, filename) {
      const name = filename.replace(/\.[^.]+$/, "");
      if (kind === "memory") {
        if (!mem || (memDirty() && !(await confirmDiscard()))) return;
        openMemory(null);
        memDraft.text = text;
        render();
        return;
      }
      if (kind === "mcp") {
        const found = serversIn(text);
        if (!found?.length || found.some((x) => !remote(x) || typeof x.url !== "string")) return status("请选择 HTTP 或 SSE 服务 JSON", "err");
        if (found.length === 1) editServer(null, { ...found[0], agents: [] }); else pasteMany(found, []);
        return;
      }
      importSheet(kind, text, name, /\.json$/i.test(filename));
    }
    return { active, tabs, header, renderBody, browse: openExternal, actions, editor, repository, address, packageCard, pathsOf };
  })();

  function importSheet(kind, text, fallback, json) {
    const data = json && kind !== "skills" && kind !== "instructions" ? JSON.parse(text) : {};
    if (!data || typeof data !== "object" || Array.isArray(data)) throw Error();
    const str = (value, alt = "") => typeof value === "string" ? value : alt;
    const list = (value) => Array.isArray(value) ? value.filter((item) => typeof item === "string") : [];
    const form = el("div", "editor lib-editor ios-import-sheet");
    const head = el("div", "ehead");
    head.append(el("b", "", "检查导入内容"));
    form.append(head);
    const note = el("p", "lib-intro", "新建资源，不覆盖已有的同名项目。请先检查内容，再保存到资源库。");
    form.append(note);
    const make = (label, value, lines = 1) => {
      const node = lines === 1 ? input(value, label) : el("textarea", "lib-text small");
      node.value = value;
      if (lines > 1) node.rows = lines;
      node.spellcheck = false;
      node.autocomplete = "off";
      node.setAttribute("aria-label", label);
      form.append(...field(label, node));
      return node;
    };
    const pair = kind === "env" && !json ? text.trim().match(/^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/) : null;
    const name = kind === "skills" ? null : make("名称", str(data.name, pair?.[1] || fallback));
    const description = ["commands", "subagents", "hooks"].includes(kind) ? make("描述", str(data.description)) : null;
    const paths = kind === "rules" ? make("适用路径，每行一个", list(data.paths).join("\n"), 2) : null;
    const event = kind === "hooks" ? make("事件", str(data.event, "turn-end")) : null;
    let content;
    if (kind === "env") {
      if (!json && !pair) return status("请提供单行 NAME=value 或变量 JSON", "err");
      content = make("变量值", str(data.value, pair?.[2] || ""));
      content.type = "password";
      note.textContent = "只保存到资源库。请确认这是可信的变量，不会复制或导出变量值。";
    } else if (kind === "plugins") {
      content = make("GitHub 仓库", str(data.source, json ? "" : text.trim()));
      note.textContent = "从插件清单读取仓库，先查找插件，再选择要导入的内容。";
      if (json) form.append(el("pre", "lib-md", [data.description, ...["skills", "mcp", "hooks", "subagents", "commands"].map((k) => list(data[k]).length ? k + " · " + list(data[k]).join(", ") : "")].filter((item) => typeof item === "string" && item).join("\n")));
    } else {
      const key = ({ commands: "prompt", subagents: "prompt", hooks: "command", rules: "body" })[kind];
      content = make(kind === "hooks" ? "命令模板" : kind === "skills" ? "SKILL.md" : "正文", key && json ? str(data[key]) : text, 9);
      if (kind === "skills") note.textContent = "将完整 SKILL.md 保存为新技能。顶部需要 name 和 description，不包含同目录的附件。";
    }
    const err = el("div", "editor-error");
    err.setAttribute("role", "alert");
    const bar = el("div", "bar");
    const save = async () => {
      const title = name?.value.trim() || "";
      if (name && !title && kind !== "plugins") { err.textContent = "请填写名称"; return; }
      const value = content.value;
      if (!value.trim() && kind !== "env") { err.textContent = "请填写内容"; return; }
      if (kind === "plugins") {
        if (!phone.repository(value.trim())) { err.textContent = "请填写公开的 GitHub 仓库"; return; }
        const source = page.querySelector('input[data-lib="plsource"]');
        if (!source) { err.textContent = "请重新打开 Claude 插件页"; return; }
        await closeLibModal(true);
        source.value = value.trim();
        source.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
        return;
      }
      const common = { name: title, agents: [] };
      const desc = description?.value.trim() || "";
      const id = "s" + Date.now().toString(36);
      const requests = {
        instructions: () => ["instructions/save", { create: { name: title, id }, texts: { [id]: value } }],
        skills: () => ["device/skill", { text: value }],
        env: () => ["env/save", { env: { ...common, value } }],
        hooks: () => ["hooks/save", { hook: { ...common, description: desc, event: event.value.trim(), matcher: str(data.matcher), timeout: Number.isInteger(data.timeout) ? data.timeout : 0, command: value } }],
        commands: () => ["commands/save", { command: { ...common, description: desc, prompt: value } }],
        subagents: () => ["subagents/save", { subagent: { ...common, description: desc, prompt: value, model: str(data.model), effort: str(data.effort), skills: list(data.skills), mcp: list(data.mcp) } }],
        rules: () => ["rules/save", { rule: { ...common, paths: phone.pathsOf(paths.value), body: value } }]
      };
      const [endpoint, payload] = requests[kind]();
      if (await change(endpoint, payload, "已保存到资源库")) await closeLibModal(true);
    };
    const go = button(kind === "plugins" ? "查找插件" : "保存到资源库", "primary", save);
    bar.append(button("取消", "", closeLibModal), el("span", "grow"), go);
    form.append(err, bar);
    modal = { save: () => go.click() };
    openLib(form);
  }
