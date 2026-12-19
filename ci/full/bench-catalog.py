from __future__ import annotations

import json
import os
import statistics
import subprocess
import tempfile
from pathlib import Path
from typing import Any

base: str = '56746fc1462cd6a2b7503ff4d0a9a83742ccefc7'
root: Path = Path.cwd()
source: Path = root / 'build/core/source'
output: Path = root / 'build/full/tests'
assert os.environ.get('GITHUB_ACTIONS') == 'true'
old: str = subprocess.check_output(['git','show',base+':CoreBridge/overlay/mobile_catalog.go'],text=True)
start: int = old.index('func IOSWindowPackages(')
lookup: str = old[start:old.index('\n}',start)+2].replace('func IOSWindowPackages(', 'func previousWindowPackages(')
harness: str = Path('ci/full/bench-mobile.go').read_text()
pair: str = harness[harness.index('func mobilePair'):harness.index('func TestMobileListParity')]
code: str = '''package plugin
import (
  "fmt"
  "reflect"
  "runtime"
  "testing"
  "time"
)
''' + lookup + '\n' + pair + '''
func TestCatalogComparison(t *testing.T) {
  for _,n:=range []int{1,16,128,512,1024} {
    t.Run(fmt.Sprint(n),func(t *testing.T){
      entries:=iosCatalogFixture(t,n)
      before:=func()[2]map[string]string {
        var result [2]map[string]string
        for i:=range result {
          roots,err:=previousWindowPackages(entries)
          if err!=nil || len(roots)!=n {t.Fatal("incomplete baseline")}
          result[i]=roots
        }
        return result
      }
      after:=func()[2]map[string]string {
        catalog:=IOSCatalog{Entries:entries}
        roots:=make(map[string]string,n)
        for _,e:=range catalog.Entries {
          if root:=catalog.Resolve(e.Spec); root!="" { roots[e.Spec]=root }
        }
        if catalog.Incomplete || len(roots)!=n {t.Fatal("incomplete result")}
        return [2]map[string]string{roots,roots}
      }
      mobilePair(t,fmt.Sprintf("npm-targets-%d",n),1,before,after)
    })
  }
}
'''
with tempfile.TemporaryDirectory() as tmp:
  case: Path = Path(tmp).resolve() / 'catalog_test.go'
  case.write_text(code)
  config: Path = case.with_suffix('.json')
  config.write_text(json.dumps({'Replace':{str(source/'internal/plugin/mobile_comparison_test.go'):str(case)}}))
  proc: subprocess.CompletedProcess = subprocess.run(['go','test','-count=1','-timeout=6m','-tags=nogui',f'-overlay={config}','-v','-run','^TestCatalogComparison$','./internal/plugin'],cwd=source,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
  print(proc.stdout)
  proc.check_returncode()
rows: dict[str,list[list[int]]] = {}
for line in proc.stdout.splitlines():
  if 'mobile-sample ' not in line:
    continue
  name,*cols=line.split('mobile-sample ',1)[1].split()
  rows.setdefault(name,[]).append(list(map(int,cols)))
assert len(rows)==5
summary: dict[str,Any] = {'base':base,'head':os.environ['GITHUB_SHA'],'scope':'npm target resolution for pages and panels, two independent reads in 2.0.13 vs one shared read, same fixture and manifests, AB/BA with parity, excludes rendering and HTTP','cases':{},'samples':rows}
for name,items in rows.items():
  assert [x[0] for x in items]==list(range(12))
  old_ms,new_ms = [statistics.median(x[i]/1e6 for x in items) for i in (2,3)]
  summary['cases'][name]={'old_ms':old_ms,'new_ms':new_ms,'speedup':old_ms/new_ms}
print(summary['cases'])
(output/'bench-catalog.json').write_text(json.dumps(summary,indent=2)+'\n')
