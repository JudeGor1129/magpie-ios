from __future__ import annotations

import json
import os
import platform
import statistics
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "build/core/source"
UPSTREAM = ROOT / os.environ.get("UPSTREAM_DIR", "build/upstream")
REPORT = ROOT / "build/full/tests"
PIN: str = (ROOT / "UPSTREAM_SHA").read_text().strip()


def command(*args: str) -> str:
  return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def original(file: str, name: str, alias: str) -> str:
  path = f"internal/library/{file}.go"
  text = command("git", "-C", str(UPSTREAM), "show", f"{PIN}:{path}")
  begin = text.index(f"func {name}")
  body = text[begin:text.index("\n}", begin) + 2]
  if body in (SOURCE / path).read_text():
    raise RuntimeError(f"Unpatched production function {name}")
  return body.replace(f"func {name}", f"func {alias}", 1)


def sample() -> str:
  if command("git", "-C", str(UPSTREAM), "rev-parse", "HEAD") != PIN:
    raise RuntimeError("Unexpected upstream revision for library benchmark")
  source = Path(__file__).with_suffix(".go").read_text()
  source += "\n" + original("skills", "unhiddenFirst", "originalUnhidden")
  source += "\n" + original("skillnew", "skillDirsIn", "originalDirs").replace("unhiddenFirst(", "originalUnhidden(")
  source += "\n" + original("market", "MarketServers", "originalMarket")
  tests = "TestMobileListParity|TestMobileLibraryTimings|TestNewBase|TestRepoWithAPluginCopyListsEachSkillOnce|TestRepoWithARoutingSkillListsItsSkillsToo|TestMarketServersPopular"
  with tempfile.TemporaryDirectory() as temp:
    case = Path(temp).resolve() / "mobile_test.go"
    overlay = case.with_suffix(".json")
    case.write_text(source + "\n")
    virtual = SOURCE / "internal/library/mobile_list_test.go"
    overlay.write_text(json.dumps({"Replace": {str(virtual): str(case)}}))
    args = ["go", "test", "-count=1", "-timeout=4m", "-tags=nogui", f"-overlay={overlay}",
            "-v", "-run", f"^({tests})$", "./internal/library"]
    run = subprocess.run(args, cwd=SOURCE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
  REPORT.mkdir(parents=True, exist_ok=True)
  (REPORT / "bench-mobile.log").write_text(run.stdout)
  print(run.stdout)
  run.check_returncode()
  for name in tests.split("|"):
    if f"--- PASS: {name} (" not in run.stdout:
      raise RuntimeError(f"Missing pass for {name}")
  return run.stdout


def stats(rows: list[list[int]], index: int) -> dict[str, float]:
  ns = [r[2 + index] / r[1] for r in rows]
  median = statistics.median(ns)
  return {"p50_ns": median, "mad_ns": statistics.median(abs(x - median) for x in ns),
          "p50_allocated_bytes": statistics.median(r[4 + index] / r[1] for r in rows)}


def main() -> None:
  data: dict[str, list[list[int]]] = {}
  for line in sample().splitlines():
    if "mobile-sample " in line:
      name, *values = line.split("mobile-sample ", 1)[1].split()
      data.setdefault(name, []).append([int(x) for x in values])
  if len(data) != 8:
    raise RuntimeError("Incomplete workload matrix")
  result = {}
  for name, rows in data.items():
    if [r[0] for r in rows] != list(range(12)):
      raise RuntimeError(f"Incomplete samples for {name}")
    old, new = stats(rows, 0), stats(rows, 1)
    a, b = old["p50_ns"], new["p50_ns"]
    result[name] = {"baseline": old, "production": new, "speedup": a / b,
                    "delta_ns": b - a, "reduction_pct": 100 * (1 - b / a), "met_100x": a >= 100 * b}
    print(f"{name}: {a / 1e6:.4f} -> {b / 1e6:.4f} ms/op ({a / b:.2f}x)")
  summary = {
    "base_commit": PIN, "upstream": PIN, "candidate": os.getenv("GITHUB_SHA"),
    "host": platform.platform(), "cpu": platform.machine(), "go": command("go", "version"),
    "tags": "nogui", "warmups": 2, "rounds": 12, "order": "AB/BA", "parity": True,
    "fixtures": {"skillDirsIn": "generated flat tree of unique embedded market_skills.json skill IDs, sorted prefixes, base=skills, only SKILL.md blobs",
                 "MarketServers": "empty query, remote-first installed subset of featured + embedded registry; large imports include desktop entries"},
    "all_met_100x": all(r["met_100x"] for r in result.values()), "cases": result,
    "columns": ["round", "batch", "baseline_total_ns", "production_total_ns", "baseline_total_bytes", "production_total_bytes"],
    "samples": data,
  }
  (REPORT / "bench-mobile.json").write_text(json.dumps(summary, indent=2) + "\n")


if __name__ == "__main__":
  main()
