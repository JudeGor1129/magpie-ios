package plugin

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/yetone/magpie/internal/settings"
)

func TestIOSNPMWorkBuddyDiscovery(t *testing.T) {
	data, err := os.ReadFile(os.Getenv("MAGPIE_TEST_WORKBUDDY_TGZ"))
	if err != nil {
		t.Fatal(err)
	}
	if err := iosNPMVerifyIntegrity(data, iosNPMDist{Integrity: "sha512-G5MFLfCDzluXKifvXzIrC95MBIEgyROUPqb78oiizkV6oJO5uk8ipGGdqUe9m4Vw4wEPZoTw4sHMfpT8sm6gLw=="}); err != nil {
		t.Fatal(err)
	}
	files, err := iosNPMTarballFiles(data)
	if err != nil {
		t.Fatal(err)
	}
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, "config"))
	manifest := iosNPMManifestMap(files["package.json"])
	name, version := iosNPMString(manifest["name"]), iosNPMString(manifest["version"])
	if name != "@magpie-community/opencode-workbuddy-auth" || version != "0.2.75" {
		t.Fatal("unexpected WorkBuddy package")
	}
	b := IOSPackageBundle{Name: name, Version: version, Manifest: manifest, ManifestData: files["package.json"], Files: files, Entry: iosNPMModuleEntry(manifest, files)}
	root := filepath.Join(settings.Dir(), "ios-plugins", "bundle-"+IOSNPMBundleDigest(b))
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	if err := BuildIOSPluginBundle(root, b, "magpie.generated.cjs"); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := ValidateIOSPluginBundle(ctx, root); err != nil {
		t.Fatalf("validation: %v", err)
	}
	vm, err := mobileOpen(ctx, root)
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	if err := vm.call(ctx, "providerInit", map[string]any{"spec": root}, &ids); err != nil || len(ids) != 2 {
		t.Fatalf("WorkBuddy init: %v %v", ids, err)
	}
	var rows []Provider
	if err := vm.call(ctx, "providerList", map[string]any{}, &rows); err != nil {
		t.Fatal(err)
	}
	need := map[string]bool{"workbuddy": true, "workbuddy-ai": true}
	for _, row := range rows {
		methods := map[string]bool{}
		for _, m := range row.Methods {
			methods[m.Type] = true
		}
		if !need[row.ID] || !methods["oauth"] || !methods["api"] || len(row.Models) == 0 {
			t.Fatalf("%s: methods=%v models=%d", row.ID, methods, len(row.Models))
		}
		delete(need, row.ID)
		t.Logf("%s registered %d models", row.ID, len(row.Models))
	}
	if len(need) != 0 {
		t.Fatalf("missing %v", need)
	}
}
