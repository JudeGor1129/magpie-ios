set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p build/full/tests
xcrun simctl list devices available --json > build/full/tests/devices.json
SIMULATOR_ID="$(python3 - <<'PY'
import json
import re
from pathlib import Path
from typing import Any
state: dict[str, Any] = json.loads(Path('build/full/tests/devices.json').read_text())

def pick(major: int) -> tuple[str, int]:
  devices: list[tuple[bool, int, bool, str, int]] = []
  for runtime, items in state['devices'].items():
    match: re.Match[str] | None = re.search(r'iOS-(\d+)-(\d+)', runtime)
    if not match or int(match[1]) != major:
      continue
    minor: int = int(match[2])
    preferred: bool = minor == {26: 2, 18: 5, 17: 0, 16: 0, 15: 0}[major]
    models: tuple[str, ...] = {15: ('iPhone 13 Pro', 'iPhone 13'), 16: ('iPhone 14 Pro', 'iPhone 14'), 17: ('iPhone 15 Pro',)}.get(major, ('iPhone 17 Pro', 'iPhone 16 Pro'))
    for item in items:
      name: str = item.get('name', '')
      if item.get('isAvailable') and name.startswith('iPhone'):
        devices.append((preferred, -minor if major <= 17 else minor, name in models, item['udid'], minor))
  return max(devices)[-2:] if devices else ('', -1)

main, _ = pick(26)
if not main:
  raise SystemExit('An available iOS 26 iPhone simulator is required')
for major, label in ((18, 'legacy'), (17, 'legacy17'), (16, 'legacy16'), (15, 'legacy15')):
  device, minor = pick(major)
  Path(f'build/full/tests/{label}-id').write_text(device)
  Path(f'build/full/tests/{label}-minor').write_text(str(minor))
print(main)
PY
)"
xcrun simctl bootstatus "$SIMULATOR_ID" -b
xcodebuild test \
  -project MagpieFull.xcodeproj \
  -scheme MagpieFull \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -configuration Debug \
  -derivedDataPath build/full/DerivedData-tests \
  -resultBundlePath build/full/tests/Magpie.xcresult \
  -parallel-testing-enabled NO \
  -maximum-concurrent-test-simulator-destinations 1 \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  MAGPIE_BUNDLE_ID="${MAGPIE_BUNDLE_ID:-com.magpie.client}" \
  2>&1 | tee build/full/tests/test.log
xcrun xcresulttool get test-results summary --path build/full/tests/Magpie.xcresult --format json > build/full/tests/summary.json
python3 - <<'PY'
import json
from pathlib import Path
from typing import Any
summary: dict[str, Any] = json.loads(Path('build/full/tests/summary.json').read_text())
passed: int = int(summary.get('passedTests', 0))
failed: int = int(summary.get('failedTests', 0))
skipped: int = int(summary.get('skippedTests', 0))
assert passed >= 58 and failed == 0 and skipped == 0, (passed, failed, skipped)
print({'passed': passed, 'failed': failed, 'skipped': skipped})
PY
python3 ci/full/page-timing.py "$SIMULATOR_ID"
record_legacy_status() {
  echo "$1"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n\n' "${1#::warning::}" >> "$GITHUB_STEP_SUMMARY"
  fi
}

active_id="$SIMULATOR_ID"
for major in 18 17 16 15; do
  label=legacy
  bundle=Legacy
  cases=(
    -only-testing:MagpieUITests/NativeSmokeTests/testDarkStartAndLocalUsage
    -only-testing:MagpieUITests/NativeSmokeTests/testLegacyWebContentStopsAtTabBar
    -only-testing:MagpieUITests/NativeSmokeTests/testProvidersViewportFullscreenAndTabRecovery
    -only-testing:MagpieTests/NativeSurfaceTests/testReadableStatusAndOverlays
  )
  if [[ "$major" -le 17 ]]; then
    label="legacy$major"
    bundle="Legacy$major"
    cases+=(-only-testing:MagpieUITests/NativeSmokeTests/testLocalCoreStartsAndRealWebUIResponds)
  fi
  if [[ "$major" -le 16 ]]; then
    cases+=(-only-testing:MagpieUITests/NativeSmokeTests/testPageMenuWebNavigationBackAndReload)
  fi
  if [[ "$major" == 15 ]]; then
    cases+=(
      -only-testing:MagpieUITests/NativeSmokeTests/testSettingsDestinationsAreAccessibleOffline
      -only-testing:MagpieUITests/NativeSmokeTests/testCompactPluginWebTabsAndReturnToProviders
      -only-testing:MagpieUITests/NativeSmokeTests/testMobileLibraryExposesAllFifteenSections
      -only-testing:MagpieTests/NativeRecoveryTests/testAutomaticRebuildBudgetSurvivesReplacementAndRapidCrashes
    )
  fi
  report="build/full/tests/$label"
  legacy_id="$(cat "$report-id")"
  minor="$(cat "$report-minor")"
  if [[ -z "$legacy_id" ]]; then
    if [[ "$major" == 18 || ( "$major" == 15 && "${REQUIRE_IOS15_RUNTIME:-0}" == 1 ) ]]; then
      echo "iOS $major regression runtime required" >&2; exit 1
    fi
    record_legacy_status "::warning::No available iOS $major iPhone simulator. iOS $major is untested."
    printf '{"platform":"iOS %s","status":"untested","reason":"no available iPhone simulator"}\n' "$major" > "$report.json"
    continue
  fi
  if [[ "$major" == 17 && "$minor" -ge 4 ]]; then
    record_legacy_status "::warning::Only iOS 17.4 or later is available. iOS 17.0-17.3 remains untested."
  fi
  if [[ "$major" -le 16 && "$minor" -gt 0 ]]; then
    record_legacy_status "::warning::Lowest installed iOS $major runtime is $major.$minor. iOS $major.0 remains untested."
  fi
  echo "Running iOS $major.$minor simulator smoke tests on $(uname -m)"
  xcrun simctl shutdown "$active_id"
  xcrun simctl bootstatus "$legacy_id" -b
  active_id="$legacy_id"
  xcodebuild test-without-building \
    -project MagpieFull.xcodeproj -scheme MagpieFull -configuration Debug \
    -destination "platform=iOS Simulator,id=$legacy_id" \
    -derivedDataPath build/full/DerivedData-tests \
    -resultBundlePath "build/full/tests/$bundle.xcresult" \
    -parallel-testing-enabled NO \
    "${cases[@]}" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    MAGPIE_BUNDLE_ID="${MAGPIE_BUNDLE_ID:-com.magpie.client}" \
    2>&1 | tee "$report.log"
  xcrun xcresulttool get test-results summary --path "build/full/tests/$bundle.xcresult" --format json > "$report.json"
  python3 - "$report.json" "$major.$minor" "${#cases[@]}" <<'PY'
import json
import sys
from pathlib import Path
results: dict = json.loads(Path(sys.argv[1]).read_text())
counts: tuple[int,int,int] = (results['passedTests'], results['failedTests'], results['skippedTests'])
if counts != (int(sys.argv[3]), 0, 0):
  raise SystemExit(f'iOS {sys.argv[2]} unexpected passed, failed, skipped counts: {counts}')
results.update(platform='iOS '+sys.argv[2], status='passed')
Path(sys.argv[1]).write_text(json.dumps(results, indent=2))
PY
  record_legacy_status "iOS $major.$minor ($(uname -m)) passed ${#cases[@]} simulator smoke test(s). CoreML inference was not verified."
done
