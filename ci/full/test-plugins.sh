set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
mkdir -p build/full/tests
(
  cd build/core/source
  go test -json -count=1 -timeout 3m -tags nogui ./cmd/magpieios
) | tee build/full/tests/plugins.jsonl
(
  cd build/core/source
  go test -json -count=1 -timeout 3m -tags nogui -run '^(TestQuotasOverLAN|TestIOSGatewayBatchSnapshot|TestIOSGatewayBatchLifecycle)$' ./internal/gateway
) | tee -a build/full/tests/plugins.jsonl
(
  cd build/core/source
  go test -json -count=1 -timeout 3m -tags nogui -run '^(TestIOSWebShareHandler|TestIOSLibrary)' ./internal/gui ./internal/library
) | tee -a build/full/tests/plugins.jsonl
python3 - <<'PY'
import json
from pathlib import Path
from typing import Any
path: Path = Path('build/full/tests/plugins.jsonl')
events: list[dict[str, Any]] = [json.loads(line) for line in path.read_text().splitlines() if line.startswith('{')]
results: dict[str, str] = {str(event['Test']): str(event['Action']) for event in events if event.get('Test') and event.get('Action') in {'pass', 'fail', 'skip'}}
passed: list[str] = sorted(name for name, action in results.items() if action == 'pass')
failed: list[str] = sorted(name for name, action in results.items() if action == 'fail')
skipped: list[str] = sorted(name for name, action in results.items() if action == 'skip')
required: set[str] = {
  'TestWebShareAddressDiscoveryFiltersToPrivateLANInterfaces',
  'TestWebShareBusyCountsActiveWorkButNotLongLivedIdleRequests',
  'TestWebShareConfigPersistsOnlyAddressAndPort',
  'TestIOSWebShareHandlerAllowsAuthenticatedLANPeerWithoutClientCertificate',
  'TestIOSWebShareHandlerServesPageAndAPIToSeparateBrowsers',
  'TestIOSGatewayBatchSnapshot',
  'TestIOSGatewayBatchLifecycle',
  'TestIOSLibraryPackages',
  'TestIOSLibraryLoopbackOnly',
  'TestIOSLibraryAttachment',
  'TestIOSLibrarySkillImport',
  'TestIOSLibrarySkillInvalidInput',
  'TestIOSPluginImportRejectsBeforeListMutation',
  'TestIOSPluginImportRunsAndIsIdempotentAcrossOffOn',
  'TestIOSPluginImportAcceptsDefaultHooksStrategiesAndUsage',
  'TestIOSBunHooksTypeScriptExecutes',
  'TestIOSBunToolsTypeScriptExecutes',
  'TestQuotasOverLAN'
}
assert required.issubset(passed), sorted(required.difference(passed))
assert passed and not failed and not skipped, (passed, failed, skipped)
assert any(event.get('Action') == 'pass' and not event.get('Test') for event in events), 'Go package did not pass'
summary: dict[str, Any] = {'runtime': 'macOS Go host using pinned upstream moejs', 'passed': len(passed), 'failed': len(failed), 'skipped': len(skipped), 'required': sorted(required), 'tests': passed}
Path('build/full/tests/plugin-summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')
print(summary)
PY
