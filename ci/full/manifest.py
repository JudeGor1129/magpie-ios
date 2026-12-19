from typing import Any
from pathlib import Path
import hashlib
import json
import os
import plistlib
import struct
import re
import subprocess
import sys
import zipfile


def command(*args: str) -> str:
  return subprocess.check_output(args, text=True, stderr=subprocess.DEVNULL).strip()


def check_deployment(archive: zipfile.ZipFile, path: str, info: dict[str, Any]) -> None:
  if info.get('MinimumOSVersion') != '16.0':
    raise SystemExit(f'Unexpected deployment target in {path}')
  with archive.open(path) as binary:
    header: bytes = binary.read(32)
    magic, cpu, _, _, count, size = struct.unpack_from('<6I', header)
    if magic != 0xfeedfacf or cpu != 0x0100000c or size > 4 << 20:
      raise SystemExit(f'Expected a thin arm64 binary in {path}')
    commands: bytes = binary.read(size)
    offset: int = 0
    for _ in range(count):
      cmd, length = struct.unpack_from('<II', commands, offset)
      if length < 8 or offset + length > len(commands):
        raise SystemExit(f'Malformed load command in {path}')
      if cmd == 0x32 and length >= 24:
        platform, minimum = struct.unpack_from('<II', commands, offset + 8)
        if platform == 2 and minimum == 16 << 16:
          return
        break
      offset += length
  raise SystemExit(f'Missing iOS 16.0 device target in {path}')


def main() -> None:
  ipa: Path = Path(sys.argv[1]).resolve()
  mode: str = sys.argv[2]
  if mode != 'unsigned' or not ipa.is_file():
    raise SystemExit('This pipeline accepts unsigned artifacts only')
  requested_bundle: str = os.environ.get('MAGPIE_BUNDLE_ID', 'com.magpie.client')
  with zipfile.ZipFile(ipa) as archive:
    names: list[str] = archive.namelist()
    if len(names) != len(set(names)):
      raise SystemExit('Duplicate paths in IPA')
    for name in names:
      pieces: list[str] = name.split('/')
      if name.startswith('/') or '..' in pieces or '\\' in name or not name.startswith('Payload/'):
        raise SystemExit('Unsafe IPA path')
      if any(part in {'signing', '.git', '.env', '_CodeSignature'} for part in pieces):
        raise SystemExit('Unexpected private data or signature in unsigned IPA')
      if name.endswith(('.p12', '.p8', '.key', '.keychain-db', '.mobileprovision', '.provisionprofile')):
        raise SystemExit('Unexpected certificate, keychain or profile in unsigned IPA')
    app_root: str = 'Payload/Magpie.app/'
    app: dict[str, Any] = plistlib.loads(archive.read(app_root + 'Info.plist'))
    executable: str = app_root + app['CFBundleExecutable']
    if executable not in names:
      raise SystemExit('Missing application executable')
    if app.get('CFBundleIdentifier') != requested_bundle:
      raise SystemExit('Built bundle identifier does not match MAGPIE_BUNDLE_ID')
    if not app.get('CFBundleIcons') and not app.get('CFBundleIconName'):
      raise SystemExit('Missing compiled application icon metadata')
    if 'public.zip-archive' not in json.dumps(app.get('CFBundleDocumentTypes', [])):
      raise SystemExit('Missing document registration for plugin archives')
    if requested_bundle + '.backup' not in app.get('BGTaskSchedulerPermittedIdentifiers', []) or 'processing' not in app.get('UIBackgroundModes', []):
      raise SystemExit('Missing background backup registration')
    extension_root: str = app_root + 'PlugIns/MagpieShare.appex/'
    extension: dict[str, Any] = plistlib.loads(archive.read(extension_root + 'Info.plist'))
    extension_executable: str = extension_root + extension['CFBundleExecutable']
    if extension.get('CFBundleIdentifier') != requested_bundle + '.share' or extension_executable not in names:
      raise SystemExit('Missing embedded Magpie Share extension')
    check_deployment(archive, executable, app)
    check_deployment(archive, extension_executable, extension)
  revision: str = Path('UPSTREAM_SHA').read_text().strip()
  source_commit: str = command('git', 'rev-parse', 'HEAD')
  if not all(re.fullmatch(r'[0-9a-f]{40}', value) for value in (revision, source_commit)):
    raise SystemExit('Invalid source revision')
  native_summary: dict[str, Any] = json.loads(Path('build/full/tests/summary.json').read_text())
  native_counts: dict[str, int] = {key: int(native_summary.get(field, 0)) for key, field in {'passed': 'passedTests', 'failed': 'failedTests', 'skipped': 'skippedTests'}.items()}
  plugin_summary: dict[str, Any] = json.loads(Path('build/full/tests/plugin-summary.json').read_text())
  if native_counts['passed'] < 58 or native_counts['failed'] or native_counts['skipped']:
    raise SystemExit('Native regression gate did not pass')
  required_plugins: set[str] = set(plugin_summary.get('required', []))
  if len(required_plugins) < 38 or not required_plugins.issubset(set(plugin_summary.get('tests', []))) or plugin_summary.get('bun_version') != '1.4.2' or plugin_summary.get('reference_scope') != 'TypeScript module loading and simple output only' or int(plugin_summary.get('passed', 0)) < 50 or plugin_summary.get('failed') or plugin_summary.get('skipped'):
    raise SystemExit('Local plugin and resource library regression gate did not pass')
  benchmark: dict[str, Any] = json.loads(Path('build/full/tests/bench-mobile.json').read_text())
  if benchmark.get('upstream') != revision or benchmark.get('base_commit') != revision or benchmark.get('candidate') != source_commit or benchmark.get('parity') is not True or len(benchmark.get('cases', {})) != 8:
    raise SystemExit('Algorithm benchmark evidence is incomplete or uses the wrong baseline')
  code_size: dict[str, Any] = json.loads(Path('build/full/tests/code-size.json').read_text())
  if code_size.get('baseline_commit') != '56746fc1462cd6a2b7503ff4d0a9a83742ccefc7' or code_size.get('candidate_commit') != source_commit:
    raise SystemExit('Code size report uses the wrong comparison range')
  catalog = json.loads(Path('build/full/tests/bench-catalog.json').read_text())
  if catalog['base'] != code_size['baseline_commit'] or catalog['head'] != source_commit or len(catalog['cases']) != 5:
    raise SystemExit('Unexpected package catalog baseline')
  sha: str = hashlib.sha256(ipa.read_bytes()).hexdigest()
  manifest: dict[str, Any] = {
    'schema': 1,
    'minimum_ios': '16.0',
    'legacy_runtimes': [json.loads(Path(f'build/full/tests/{name}.json').read_text()) for name in ('legacy16','legacy17','legacy')],
    'app': 'Magpie',
    'share_extension': {'bundle_id': extension['CFBundleIdentifier'], 'embedded': True},
    'bundle_id': app['CFBundleIdentifier'],
    'version': app.get('CFBundleShortVersionString'),
    'build': app.get('CFBundleVersion'),
    'source_commit': source_commit,
    'upstream_repository': 'https://github.com/yetone/magpie',
    'upstream_commit': revision,
    'signing': 'unsigned',
    'directly_installable': False,
    'local_certificate_signing_required': True,
    'verification': {'native_simulator': native_counts, 'local_middleware_host': plugin_summary, 'algorithm_benchmark': benchmark, 'code_size': code_size, 'signed_device': False, 'remote_plugin_execution': 'not validated'},
    'sha256': sha,
    'xcode': command('xcodebuild', '-version'),
    'go': command('go', 'version'),
    'github_run_id': os.environ.get('GITHUB_RUN_ID'),
    'github_run_attempt': os.environ.get('GITHUB_RUN_ATTEMPT')
  }
  (ipa.parent / 'build-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
  (ipa.parent / 'SHA256SUMS').write_text(f'{sha}  {ipa.name}\n')
  print('Validated unsigned IPA and wrote SHA-256 manifest; local signing is required')


if __name__ == '__main__':
  main()
