package plugin

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/yetone/magpie/internal/settings"
)

func iosCatalogFixture(t *testing.T, n int) []Entry {
	t.Helper()
	home := filepath.Join(t.TempDir(), "Containers/Data/Application/12345678-1234-1234-1234-123456789abc/Library/Application Support/Magpie/config")
	t.Setenv("XDG_CONFIG_HOME", home)
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	base := filepath.Join(settings.Dir(), "ios-plugins")
	m := iosNPMRegistryMap{Packages: map[string]string{}}
	entries := make([]Entry, n)
	for i := range entries {
		name := fmt.Sprintf("@fixture/entry-%d", i)
		root := filepath.Join(base, fmt.Sprintf("bundle-%064x", i+1))
		if err := os.MkdirAll(root, 0700); err != nil {
			t.Fatal(err)
		}
		data := []byte(fmt.Sprintf(`{"name":%q,"version":"1.0.0"}`, name))
		if err := os.WriteFile(filepath.Join(root, "package.json"), data, 0600); err != nil {
			t.Fatal(err)
		}
		entries[i].Spec = name + "@1.0.0"
		m.Packages[name] = root
	}
	raw, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	if err := writeWhole(iosNPMRegistryPath(), raw); err != nil {
		t.Fatal(err)
	}
	return entries
}

func TestIOSNPMCatalogMovedContainer(t *testing.T) {
	entries := iosCatalogFixture(t, 2)
	root, ok := IOSPackageTarget(entries[0].Spec)
	if !ok {
		t.Fatal("missing original")
	}
	old := strings.Replace(root, "12345678-1234-1234-1234-123456789abc", "abcdef01-0000-0000-0000-000000000000", 1)
	if old == root || iosCurrentBundle(old) != root {
		t.Fatal("relocation failed")
	}
	for _, p := range []string{old + "/entry.js", strings.Replace(old, "/Application/", "/Other/", 1), old + "x", filepath.Join(t.TempDir(), filepath.Base(root))} {
		if iosCurrentBundle(p) != p {
			t.Fatal("unexpected relocation")
		}
	}
	raw, err := json.Marshal(List{Plugins: []Entry{{Spec: old, Off: true}}})
	if err != nil || writeWhole(ListPath(), raw) != nil {
		t.Fatal("fixture")
	}
	l, err := LoadNow()
	if err != nil || len(l.Plugins) != 1 || l.Plugins[0].Spec != root || !l.Plugins[0].Off {
		t.Fatal("relaunch lost original state")
	}
}

func TestIOSNPMCatalogAtomicRead(t *testing.T) {
	entries := iosCatalogFixture(t, 12)
	m, err := readIOSRegistry()
	if err != nil {
		t.Fatal(err)
	}
	full, _ := json.Marshal(m)
	empty := []byte(`{"packages":{}}`)
	path := iosNPMRegistryPath()
	var work sync.WaitGroup
	gate := make(chan struct{})
	for i := range 9 {
		work.Go(func() {
			<-gate
			for round := range 20 {
				if i == 0 {
					if err := writeWhole(path, [][]byte{empty, full}[round%2]); err != nil {
						t.Error(err)
						return
					}
				} else {
					roots, err := IOSWindowPackages(entries)
					if err != nil || len(roots) != 0 && len(roots) != len(entries) {
						t.Errorf("torn catalog: %d %v", len(roots), err)
						return
					}
				}
			}
		})
	}
	close(gate)
	work.Wait()
	if err := writeWhole(path, []byte(`{"packages":`)); err != nil {
		t.Fatal(err)
	}
	if _, err := IOSWindowPackages(entries); err == nil {
		t.Fatal("unreadable catalog treated as uninstall")
	}
}

func TestIOSNPMCatalogInvalidActivation(t *testing.T) {
	iosCatalogFixture(t, 1)
	raw := []byte(`{"plugins":[{"spec":"one"},{"spec":"two","off":"true"}]}`)
	if err := writeWhole(ListPath(), raw); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if _, err := LoadNow(); err == nil {
			t.Fatal("invalid activation silently enabled")
		}
	}
	if err := SetOff("one", true); err == nil {
		t.Fatal("partial state persisted")
	}
	current, err := os.ReadFile(ListPath())
	if err != nil || string(current) != string(raw) {
		t.Fatal("original settings lost")
	}
}

func TestIOSNPMCatalogFailureIsolation(t *testing.T) {
	entries := iosCatalogFixture(t, 2)
	packageRoot, ok := IOSPackageTarget(entries[0].Spec)
	if !ok {
		t.Fatal("missing fixture")
	}
	entries[0].Off = true
	entries = append(entries, Entry{Spec: packageRoot})
	raw, err := json.Marshal(List{Plugins: entries})
	if err != nil || writeWhole(ListPath(), raw) != nil {
		t.Fatal("fixture")
	}
	registry, err := os.ReadFile(iosNPMRegistryPath())
	if err != nil {
		t.Fatal(err)
	}
	if err = writeWhole(iosNPMRegistryPath(), []byte(`{"packages":`)); err != nil {
		t.Fatal(err)
	}
	catalog, err := IOSActiveCatalog()
	if err != nil || len(catalog.Entries) != 2 || catalog.Entries[0].Spec != entries[1].Spec {
		t.Fatalf("activation: %v", err)
	}
	if catalog.Resolve(entries[1].Spec) != "" || !catalog.Incomplete || catalog.Resolve(packageRoot) != packageRoot {
		t.Fatal("registry failure leaked to independent local package")
	}
	if err = writeWhole(iosNPMRegistryPath(), registry); err != nil {
		t.Fatal(err)
	}
	restored, err := IOSActiveCatalog()
	if err != nil || restored.Resolve(entries[1].Spec) == "" || restored.Incomplete {
		t.Fatal("registry did not recover")
	}
	if catalog.Resolve(entries[1].Spec) != "" {
		t.Fatal("mixed registry generations")
	}
	if err = writeWhole(ListPath()+".bak", raw); err != nil {
		t.Fatal(err)
	}
	for _, broken := range []string{`{`, `null`, `{}`, `{"plugins":null}`, `{"plugins":[null]}`, `{"plugins":[{"spec":"a","off":null}]}`, `{"plugins":[{"spec":"a"},{"off":"false"}]}`} {
		if err = writeWhole(ListPath(), []byte(broken)); err != nil {
			t.Fatal(err)
		}
		active, err := IOSActiveCatalog()
		if err == nil || len(active.Entries) != 0 || len(Load().Plugins) != 0 {
			t.Fatal("unverified activation reused")
		}
		if err = SetOff(entries[1].Spec, true); err == nil {
			t.Fatal("invalid list was overwritten")
		}
	}
	if err = writeWhole(ListPath(), []byte(`{"plugins":[]}`)); err != nil {
		t.Fatal(err)
	}
	empty, err := IOSActiveCatalog()
	if err != nil || len(empty.Entries) != 0 || empty.Incomplete {
		t.Fatal("valid removal was ignored")
	}
}
