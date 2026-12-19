from __future__ import annotations

import io
import json
import subprocess
import tarfile
from pathlib import Path
from typing import Any

ROOT: Path = Path(__file__).resolve().parents[2]
BASELINE: str = "56746fc1462cd6a2b7503ff4d0a9a83742ccefc7"
EXTENSIONS: set[str] = {".swift", ".go", ".py", ".m", ".mm", ".h", ".c", ".css", ".js", ".mjs", ".sh"}


def source_counts(revision: str) -> dict[str, int]:
  archive: bytes = subprocess.check_output(["git", "archive", revision], cwd=ROOT)
  counts: dict[str, int] = {"native": 0, "core_bridge": 0, "production": 0, "whole_repo_source": 0}
  with tarfile.open(fileobj=io.BytesIO(archive)) as bundle:
    for item in bundle:
      path: Path = Path(item.name)
      if not item.isfile() or path.suffix not in EXTENSIONS:
        continue
      file: bytes = bundle.extractfile(item).read()
      try:
        lines: int = len(file.decode("utf-8").splitlines())
      except UnicodeDecodeError:
        continue
      counts["whole_repo_source"] += lines
      if path.parts[0] not in {"Native", "CoreBridge"} or path.name.endswith("_test.go") or path.parts[0] == "CoreBridge" and path.name == "build.sh":
        continue
      key: str = "native" if path.parts[0] == "Native" else "core_bridge"
      counts[key] += lines
      counts["production"] += lines
  return counts


def main() -> None:
  head: str = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
  before: dict[str, int] = source_counts(BASELINE)
  after: dict[str, int] = source_counts(head)
  report: dict[str, Any] = {
    "baseline_commit": BASELINE,
    "candidate_commit": head,
    "method": "tracked UTF-8 source lines; Native and CoreBridge production exclude Go tests and the Go build wrapper; whole_repo_source includes all tracked source and test code, not binary assets or generated build output",
    "baseline": before,
    "candidate": after,
    "delta": {key: after[key] - before[key] for key in before},
    "production_change_percent": 100 * (after["production"] / before["production"] - 1),
    "whole_repo_change_percent": 100 * (after["whole_repo_source"] / before["whole_repo_source"] - 1),
    "half_target_met": after["production"] <= before["production"] / 2,
  }
  output: Path = ROOT / "build/full/tests/code-size.json"
  output.parent.mkdir(parents=True, exist_ok=True)
  output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
  print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
  main()
