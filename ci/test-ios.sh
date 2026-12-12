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
devices: list[dict[str, Any]] = [item for runtime, items in state['devices'].items() if 'iOS' in runtime for item in items if item.get('isAvailable') and item.get('name', '').startswith('iPhone')]
if not devices:
  raise SystemExit('No available iPhone simulator')
print(devices[0]['udid'])
PY
)"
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
assert passed >= 13 and failed == 0 and skipped == 0, (passed, failed, skipped)
print({'passed': passed, 'failed': failed, 'skipped': skipped})
PY
