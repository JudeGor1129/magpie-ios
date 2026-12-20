import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

from benchmark_sources import archive_sources

base: str = '56746fc1462cd6a2b7503ff4d0a9a83742ccefc7'
root: Path = Path.cwd()
device: str = sys.argv[1]
output: Path = root / 'build/full/tests/page-timing.json'
result: dict[str, Any] = {'baseline': base, 'revision': os.environ['GITHUB_SHA'], 'simulator': device, 'timing': 'XCUITest end-to-end seconds including taps, animations and accessibility waits', 'rss': 'peak sampled simulator Magpie process KiB, excludes WebContent'}
assert os.environ.get('GITHUB_ACTIONS') == 'true'
pins: dict[str,str] = {rev: subprocess.check_output(['git','show',rev+':UPSTREAM_SHA'],text=True).strip() for rev in (base,'HEAD')}
if any(not re.fullmatch('[0-9a-f]{40}', pin) for pin in pins.values()):
  raise RuntimeError('Invalid benchmark source revision')
if subprocess.check_output(['git','-C','build/upstream','rev-parse','HEAD'],text=True).strip()!=pins['HEAD']:
  raise RuntimeError('Benchmark candidate core is not the pinned checkout')
result['upstream'] = {'before': pins[base], 'after': pins['HEAD']}
result['core'] = 'Each revision uses its own pinned core'

def sample(rev: str, independent: bool, label: str) -> dict[str, Any]:
  with tempfile.TemporaryDirectory(dir=os.environ['RUNNER_TEMP']) as tmp:
    work: Path = Path(tmp)
    archive: Path = work / 'source.tar'
    archive_sources(root, rev, archive)
    subprocess.run(['tar', '-xf', str(archive)], cwd=work, check=True)
    (work / 'build/core').mkdir(parents=True)
    if rev == 'HEAD':
      shutil.copytree(root / 'build/core/MagpieCore.xcframework', work / 'build/core/MagpieCore.xcframework')
    else:
      upstream: Path = (root if pins[rev] == pins['HEAD'] else work) / 'build/upstream'
      env: dict[str,str] = dict(os.environ, UPSTREAM_DIR=str(upstream))
      subprocess.run(['bash', 'CoreBridge/build.sh', 'simulator'], cwd=work, env=env, check=True)
      if subprocess.check_output(['git','-C',str(upstream),'rev-parse','HEAD'],text=True).strip()!=pins[rev]:
        raise RuntimeError('Benchmark baseline core is not the pinned checkout')
      subprocess.run(['xcodebuild', '-create-xcframework', '-library', 'build/core/simulator/libMagpieCore.a', '-headers', 'build/core/include', '-output', 'build/core/MagpieCore.xcframework'], cwd=work, check=True)
    shutil.copyfile(root / 'ci/full/PageTiming.swift', work / 'Tests/UI/PageTiming.swift')
    gen: Path = Path(os.environ['RUNNER_TEMP']) / 'magpie-full-xcodegen/.build/release/xcodegen'
    subprocess.run([str(gen), 'generate', '--spec', 'project-full.yml'], cwd=work, check=True)
    cmd: list[str] = ['xcodebuild', 'test', '-project', 'MagpieFull.xcodeproj', '-scheme', 'MagpieFull', '-destination', f'platform=iOS Simulator,id={device}', '-configuration', 'Debug', '-derivedDataPath', 'Derived', '-parallel-testing-enabled', 'NO', '-only-testing:MagpieUITests/PageTiming/testPageTiming', 'CODE_SIGNING_ALLOWED=NO', 'CODE_SIGNING_REQUIRED=NO']
    log: Path = work / 'timing.log'
    test_result: Path = work / 'PageTiming.xcresult'
    cmd.extend(['-resultBundlePath', str(test_result)])
    rss: list[int] = []
    with log.open('wb') as stream:
      proc: subprocess.Popen = subprocess.Popen(cmd, cwd=work, stdout=stream, stderr=subprocess.STDOUT)
      while proc.poll() is None:
        try:
          proc.wait(timeout=0.5)
        except subprocess.TimeoutExpired:
          rows: str = subprocess.check_output(['ps', '-axo', 'rss=,comm='], text=True)
          rss.extend(int(m) for m in re.findall(r'^ *([0-9]+) +.*?/Magpie\.app/Magpie$', rows, re.M))
    text: str = log.read_text(errors='replace')
    line: re.Match | None = re.search(r'MAGPIE_TIMING (\{[^\n]*\})', text)
    if proc.returncode or not line:
      diagnostic = output.parent / f'page-timing-{label}-failed.log'
      shutil.copyfile(log, diagnostic)
      if test_result.exists():
        attachments = output.parent / f'page-timing-{label}-attachments'
        subprocess.run(
          ['xcrun', 'xcresulttool', 'export', 'attachments', '--path', str(test_result), '--output-path', str(attachments)],
          check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
      print(f'Full performance diagnostic saved: {diagnostic}', flush=True)
      print('\n'.join(text.splitlines()[-180:]))
      raise RuntimeError(f'No valid timing for {rev}')
    stats: dict[str, Any] = json.loads(line[1])
    assert stats['independent'] is independent and len(stats['open']) == len(stats['return']) == 4
    stats['warm_open_median'] = statistics.median(stats['open'][1:])
    stats['warm_return_median'] = statistics.median(stats['return'][1:])
    stats['peak_rss_kib'] = max(rss, default=None)
    stats['rss_samples'] = len(rss)
    return stats

for label, revision, modern in [('before', base, True), ('after', 'HEAD', True)]:
  result[label] = sample(revision, modern, label)
  output.write_text(json.dumps(result, indent=2))
  print(label, result[label], flush=True)
