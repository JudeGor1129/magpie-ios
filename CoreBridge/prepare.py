from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
from pathlib import Path

UPSTREAM_URL: str = "https://github.com/yetone/magpie.git"
REPOSITORY: Path = Path(__file__).resolve().parents[1]
UPSTREAM_SHA: str = (REPOSITORY / "UPSTREAM_SHA").read_text().strip()
if len(UPSTREAM_SHA) != 40 or any(ch not in "0123456789abcdef" for ch in UPSTREAM_SHA):
  raise ValueError("Invalid pinned upstream SHA")
SOURCE: Path = Path(os.environ.get("UPSTREAM_DIR", str(REPOSITORY / "build" / "upstream"))).resolve()
DESTINATION: Path = REPOSITORY / "build" / "core" / "source"


def run(arguments: list[str], directory: Path | None = None) -> str:
  result: subprocess.CompletedProcess[str] = subprocess.run(arguments, cwd=directory, check=True, text=True, stdout=subprocess.PIPE)
  return result.stdout.strip()


def original(path: str) -> str:
  return run(["git", "show", f"{UPSTREAM_SHA}:{path}"], SOURCE) + "\n"


def write(path: str, content: str) -> None:
  destination: Path = DESTINATION / path
  destination.parent.mkdir(parents=True, exist_ok=True)
  destination.write_text(content)


def retag(path: str, condition: str) -> None:
  content: str = original(path)
  if not content.startswith("//go:build "):
    raise RuntimeError(f"Expected build constraint in {path}")
  write(path, f"//go:build {condition}\n" + content.split("\n", 1)[1])


def replace(path: str, old: str, new: str, count: int = 1) -> None:
  content: str = (DESTINATION / path).read_text()
  if content.count(old) != count:
    raise RuntimeError(f"Patch no longer matches {path}")
  write(path, content.replace(old, new))


def prepare(source: Path | None) -> None:
  global SOURCE
  if source is not None:
    SOURCE = source.resolve()
  if not (SOURCE / ".git").exists():
    SOURCE.parent.mkdir(parents=True, exist_ok=True)
    run(["git", "init", str(SOURCE)])
    run(["git", "remote", "add", "origin", UPSTREAM_URL], SOURCE)
    run(["git", "fetch", "--depth", "1", "origin", UPSTREAM_SHA], SOURCE)
    run(["git", "checkout", "--detach", UPSTREAM_SHA], SOURCE)
  revision: str = run(["git", "rev-parse", "HEAD"], SOURCE)
  if revision != UPSTREAM_SHA:
    raise RuntimeError(f"Expected upstream revision {UPSTREAM_SHA}, got {revision}")
  DESTINATION.mkdir(parents=True, exist_ok=True)
  archive: subprocess.Popen[bytes] = subprocess.Popen(["git", "archive", UPSTREAM_SHA], cwd=SOURCE, stdout=subprocess.PIPE)
  subprocess.run(["tar", "-xf", "-", "-C", str(DESTINATION)], stdin=archive.stdout, check=True)
  if archive.stdout is not None:
    archive.stdout.close()
  if archive.wait() != 0:
    raise RuntimeError("Cannot materialize pinned source")
  excluded: dict[str, str] = {
    "internal/proc/conn_darwin.go": "darwin && cgo && !ios",
    "internal/proc/disclaim_darwin.go": "darwin && cgo && !ios",
    "internal/autostart/autostart_sm_darwin.go": "darwin && cgo && !ios",
    "internal/dirent/watch_darwin.go": "darwin && cgo && !ios",
    "internal/agent/applink_darwin.go": "darwin && cgo && !ios",
    "internal/awake/nap_darwin.go": "darwin && cgo && !ios",
    "internal/gui/trayimage_darwin.go": "darwin && cgo && !ios",
    "internal/gui/trayimage_click_darwin.go": "darwin && cgo && !ios",
    "internal/gui/dockflap_darwin.go": "darwin && cgo && !ios",
    "internal/gui/terminal_apps_darwin.go": "darwin && cgo && !ios",
    "internal/gui/terminal_apps_darwin.m": "darwin && !ios",
  }
  fallbacks: dict[str, str] = {
    "internal/proc/conn_other.go": "ios || (!darwin && !linux && !windows)",
    "internal/proc/disclaim_other.go": "ios || !darwin || !cgo",
    "internal/dirent/watch_other.go": "ios || !darwin || !cgo",
    "internal/agent/applink_other.go": "ios || (!windows && !(darwin && cgo))",
    "internal/awake/nap_other.go": "ios || !darwin || !cgo",
    "internal/gui/trayimage_other.go": "ios || !darwin || !cgo",
    "internal/gui/dockflap_other.go": "ios || !darwin || !cgo",
    "internal/gui/terminal_apps_other.go": "ios || !darwin || !cgo",
  }
  path: str
  condition: str
  for path, condition in (excluded | fallbacks).items():
    retag(path, condition)
  replace("internal/gateway/busy.go", '\t\t\t\ts.armRelease(s.idle.restFor())\n\t\t\t}', '\t\t\t\ts.armRelease(s.idle.restFor())\n\t\t\t}\n\t\t\tiosBatchWorkChanged(s)')
  write("internal/gateway/ios_mobile.go", (REPOSITORY / "CoreBridge" / "overlay" / "ios_gateway.go").read_text())
  write("internal/gateway/ios_gateway_batch.go", (REPOSITORY / "CoreBridge" / "overlay" / "ios_gateway_batch.go").read_text())
  write("internal/gateway/ios_gateway_batch_test.go", (REPOSITORY / "CoreBridge" / "overlay" / "ios_gateway_batch_test.go").read_text())
  replace("internal/gateway/lan.go", 'if remote && !keyedFrom(r) {', 'if remote && !keyedFrom(r) && !iosShared(r) {')
  replace("internal/gateway/lan.go", 'if remote || managedKey(r) {', 'if remote || managedKey(r) || iosKeyRequired(r) {')
  replace("internal/gateway/lan.go", 'if !ok && !local(r) {', 'if !ok && (!local(r) || iosKeyRequired(r)) {')
  replace("internal/gateway/lan.go", 'func callerGuard(next http.Handler) http.Handler {\n\treturn http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {\n\t\tif access.Caller(r.Context()).KeyID == "" && managedKey(r) && (local(r) || keyedFrom(r)) {', 'func callerGuard(next http.Handler) http.Handler {\n\treturn http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {\n\t\tif access.Caller(r.Context()).KeyID == "" && ((managedKey(r) && (local(r) || keyedFrom(r))) || iosKeyRequired(r)) {')
  replace("internal/gui/api.go", 'if err := access.ConfigureLAN(in.On, in.NewKey); err != nil {', '''if os.Getenv("MAGPIE_IOS_GATEWAY") == "1" {
      fail(rw, errors.New("请在 iOS 底部的设置中管理局域网共享"))
      return
    }
    if err := access.ConfigureLAN(in.On, in.NewKey); err != nil {''')
  write("internal/provider/ios_mobile_login.go", (REPOSITORY / "CoreBridge" / "overlay" / "mobile_login.go").read_text())
  replace("internal/gui/web.go", '\tkey                 string\n', '\tkey                 string\n\tiosPage             http.Handler\n')
  replace("internal/gui/web.go", '\tw.srv = &http.Server{\n\t\tHandler:           webServed(port, key, where, box, Handler(webHost{quit}, startBackend())),\n', '\tpage := Handler(webHost{quit}, startBackend())\n\tw.iosPage = page\n\tw.srv = &http.Server{\n\t\tHandler:           webServed(port, key, where, box, page),\n')
  write("internal/gui/ios_web_share.go", (REPOSITORY / "CoreBridge" / "overlay" / "ios_web_share.go").read_text())
  write("internal/gui/ios_web_share_test.go", (REPOSITORY / "CoreBridge" / "overlay" / "web_share_test.go").read_text())
  replace("internal/provider/signin.go", "type signInFlow struct {", "type signInFlow struct {\n  iosLogin bool")
  for file, count in [("signin.go", 2), ("chatgpt_api.go", 1)]:
    replace("internal/provider/" + file, 'signInPage(w, true, ', 'if s.iosReturn(w) { return }\n  signInPage(w, true, ', count)
  path = "internal/gui/assets/i18n.js"
  content = (DESTINATION / path).read_text()
  if content.count('    "Agents": "Agent",\n') != 2 or content.count('    "Artifacts": "Artifacts",\n') != 4:
    raise RuntimeError("Expected pinned language table entries")
  content = content.replace('    "Agents": "Agent",\n', '    "Agents": "智能体",\n', 1)
  content = content.replace('    "Artifacts": "Artifacts",\n', '    "Artifacts": "制品",\n', 1)
  write(path, content)
  gui_overlay: Path = REPOSITORY / "CoreBridge" / "overlay" / "gui_ios.go"
  gui_content: str = gui_overlay.read_text()
  if not gui_content.startswith("//go:build nogui\n"):
    raise RuntimeError("Expected no-GUI iOS import helper build constraint")
  write("internal/gui/bridge_ios.go", gui_content.replace("//go:build nogui\n", "//go:build ios && nogui\n", 1))
  write("internal/gui/bridge_host.go", gui_content.replace("//go:build nogui\n", "//go:build nogui && !ios\n", 1))
  bridge: Path = DESTINATION / "cmd" / "magpieios"
  bridge.mkdir(parents=True, exist_ok=True)
  write("cmd/magpieios/revision.go", f'package main\n\nconst iosCoreVersion = "ios-{UPSTREAM_SHA[:12]}"\n')
  filename: str
  for filename in ("main.go", "gateway_batch.go", "lan.go", "web_share.go", "log.go", "startup.go", "plugins.go", "free.c"):
    shutil.copyfile(REPOSITORY / "CoreBridge" / filename, bridge / filename)
  shutil.copyfile(REPOSITORY / "CoreBridge" / "lan_test.go", bridge / "lan_test.go")
  shutil.copyfile(REPOSITORY / "CoreBridge" / "web_share_test.go", bridge / "web_share_test.go")
  shutil.copyfile(REPOSITORY / "CoreBridge" / "overlay" / "plugin_import_test.go", bridge / "plugin_import_test.go")
  (bridge / "testdata").mkdir(exist_ok=True)
  shutil.copyfile(REPOSITORY / "CoreBridge" / "examples" / "Echo.bundle.js", bridge / "testdata" / "Echo.bundle.js")
  from mobile_perf import apply as optimize_library
  from mobile_library import apply as install_library
  from mobile_plugins import apply as install_plugins
  from mobile_proxy import apply as install_proxy
  from mobile_legacy import apply as install_legacy
  optimize_library(DESTINATION)
  install_library(DESTINATION)
  install_plugins(DESTINATION)
  install_proxy(DESTINATION)
  install_legacy(DESTINATION)
  app_script: str = "internal/gui/assets/app.js"
  replace(app_script, '  const dialog = el("dialog", "action-confirm");', '''  const dialog = el("dialog", "action-confirm");
  if (typeof dialog.showModal !== "function") {
    return Promise.resolve(window.confirm(title + "\\n\\n" + message));
  }''')
  replace(app_script, '  if (await copyQuietly(text) || copyByCommand(text)) return done();', """  const login = !!btn?.closest?.('.signlink');
  if (btn && navigator.userActivation?.isActive !== false) {
    if (navigator.clipboard?.writeText) {
      try { await navigator.clipboard.writeText(text); return done(); } catch {}
    } else if (copyByCommand(text)) return done();
  }
  if (await copyQuietly(text) || copyByCommand(text)) return done();
  if (login) {
    const source = Array.from(document.querySelectorAll('.signlink code')).find(node => node.textContent === text);
    if (!source) return;
    source.classList.add('magpie-select-link');
    const range = document.createRange();
    range.selectNodeContents(source);
    const selection = window.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(range);
    status(t("Couldn't copy. Select it here and copy it yourself: {text}", {text: ''}).replace(/[:：] *$/, ''), 'err');
    return;
  }""")
  include: Path = REPOSITORY / "build" / "core" / "include"
  include.mkdir(parents=True, exist_ok=True)
  shutil.copyfile(REPOSITORY / "CoreBridge" / "MagpieCore.h", include / "MagpieCore.h")
  manifest: dict[str, object] = {"repository": UPSTREAM_URL, "revision": UPSTREAM_SHA, "tags": ["nogui"], "excluded": list(excluded), "fallbacks": list(fallbacks), "native": ["Foundation", "CoreFoundation", "CoreGraphics", "Vision", "CoreML", "Security"]}
  (REPOSITORY / "build" / "core-preparation.json").write_text(json.dumps(manifest, indent=2) + "\n")
  print(f"Prepared Magpie {UPSTREAM_SHA} at {DESTINATION}")


def main() -> None:
  parser: argparse.ArgumentParser = argparse.ArgumentParser()
  parser.add_argument("--source", type=Path)
  arguments: argparse.Namespace = parser.parse_args()
  prepare(arguments.source)


if __name__ == "__main__":
  main()
