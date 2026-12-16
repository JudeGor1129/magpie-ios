set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p build/full/tests
xcrun simctl list devices available --json > build/full/tests/devices.json
SIMULATOR_ID="$(python3 - <<'PY'
import json
from pathlib import Path
from typing import Any
state: dict[str, Any] = json.loads(Path('build/full/tests/devices.json').read_text())
import re

def pick(major: int) -> str:
  devices: list[tuple[bool, int, bool, str]] = []
  for runtime, items in state['devices'].items():
    match: re.Match[str] | None = re.search(r'iOS-(\d+)-(\d+)', runtime)
    if not match or int(match[1]) != major:
      continue
    for item in items:
      name: str = item.get('name', '')
      if item.get('isAvailable') and name.startswith('iPhone'):
        devices.append((int(match[2]) == (2 if major == 26 else 5), int(match[2]), name in ('iPhone 17 Pro', 'iPhone 16 Pro'), item['udid']))
  return max(devices)[-1] if devices else ''

main: str = pick(26)
legacy: str = pick(18)
if not main:
  raise SystemExit('An available iOS 26 iPhone simulator is required')
Path('build/full/tests/legacy-id').write_text(legacy)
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
legacy_id="$(cat build/full/tests/legacy-id)"
if [[ -n "$legacy_id" ]]; then
  xcrun simctl shutdown "$SIMULATOR_ID"
  xcrun simctl bootstatus "$legacy_id" -b
  xcodebuild test-without-building \
    -project MagpieFull.xcodeproj -scheme MagpieFull -configuration Debug \
    -destination "platform=iOS Simulator,id=$legacy_id" \
    -derivedDataPath build/full/DerivedData-tests \
    -resultBundlePath build/full/tests/Legacy.xcresult \
    -parallel-testing-enabled NO \
    -only-testing:MagpieUITests/NativeSmokeTests/testDarkStartAndLocalUsage \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    MAGPIE_BUNDLE_ID="${MAGPIE_BUNDLE_ID:-com.magpie.client}" \
    2>&1 | tee build/full/tests/legacy.log
  xcrun xcresulttool get test-results summary --path build/full/tests/Legacy.xcresult --format json > build/full/tests/legacy.json
  python3 - <<'PY'
from pathlib import Path
import json
results: dict = json.loads(Path('build/full/tests/legacy.json').read_text())
assert (results['passedTests'], results['failedTests'], results['skippedTests']) == (1, 0, 0), results
print('iOS 18 launch, usage and resume passed')
PY
else
  echo '::warning::iOS 18 runtime not available. Legacy launch is unverified.'
fi
