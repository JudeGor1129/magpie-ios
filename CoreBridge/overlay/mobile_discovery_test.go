package plugin

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/yetone/magpie/internal/settings"
)

func iosDiscoveryArchive(t *testing.T, names ...string) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	if err := tw.WriteHeader(&tar.Header{Name: "pax_global_header", Typeflag: tar.TypeXGlobalHeader, PAXRecords: map[string]string{"comment": strings.Repeat("a", 40)}}); err != nil {
		t.Fatal(err)
	}
	for _, name := range names {
		if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0600, Typeflag: tar.TypeReg, Size: 2}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte("{}")); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gz.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestIOSGitHubPAXGlobalHeader(t *testing.T) {
	files, err := iosGitTarballFiles(iosDiscoveryArchive(t, "plugin-abc/package.json", "plugin-abc/src/main.js"))
	if err != nil {
		t.Fatal(err)
	}
	if len(files) != 2 || string(files["package.json"]) != "{}" || string(files["src/main.js"]) != "{}" {
		t.Fatal("unexpected package contents")
	}
	for _, names := range [][]string{{"pax_global_header", "repo/package.json"}, {"repo", "repo/main.js"}, {"a/one", "b/two"}, {"repo/../outside"}, {"/repo/file"}, {}} {
		if _, err := iosGitTarballFiles(iosDiscoveryArchive(t, names...)); err == nil {
			t.Fatalf("accepted invalid archive %v", names)
		}
	}
}

func TestIOSGitHubRealArchive(t *testing.T) {
	data, err := os.ReadFile(os.Getenv("MAGPIE_TEST_GITHUB_TGZ"))
	if err != nil {
		t.Fatal(err)
	}
	files, err := iosGitTarballFiles(data)
	if err != nil {
		t.Fatal(err)
	}
	if len(files["package.json"]) == 0 || len(files["index.js"]) == 0 {
		t.Fatal("missing real archive content")
	}
}

func iosDiscoveryBundle(t *testing.T, files map[string][]byte, name, version, provider string) string {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, "config"))
	data := files["package.json"]
	manifest := iosNPMManifestMap(data)
	if iosNPMString(manifest["name"]) != name || iosNPMString(manifest["version"]) != version {
		t.Fatal("unexpected npm identity")
	}
	bundle := IOSPackageBundle{Name: name, Version: version, Manifest: manifest, ManifestData: data, Files: files, Entry: iosNPMModuleEntry(manifest, files)}
	root := filepath.Join(settings.Dir(), "ios-plugins", "bundle-"+IOSNPMBundleDigest(bundle))
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	if err := BuildIOSPluginBundle(root, bundle, "magpie.generated.cjs"); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if err := ValidateIOSPluginBundle(ctx, root); err != nil {
		t.Fatalf("validate %s: %v", bundle.Entry, err)
	}
	vm, err := mobileOpen(ctx, root)
	if err != nil {
		t.Fatal(err)
	}
	var providers []string
	if err := vm.call(ctx, "providerInit", map[string]any{"spec": root}, &providers); err != nil || len(providers) != 1 || providers[0] != provider {
		t.Fatalf("provider init = %v %v", providers, err)
	}
	var listed []Provider
	if err := vm.call(ctx, "providerList", map[string]any{"off": []string{provider}}, &listed); err != nil || len(listed) != 1 || listed[0].ID != provider {
		t.Fatalf("provider list missing %s: %v", provider, err)
	}
	return root
}

func TestIOSNPMNodeFSBundle(t *testing.T) {
	source := `import { readFileSync, writeFileSync, existsSync } from "node:fs"
const pkg = JSON.parse(readFileSync(new URL("./package.json",import.meta.url),"utf8"))
if (pkg.main !== "./main.mjs" || existsSync("state.txt")) throw Error("bad manifest or leaked validation state")
writeFileSync("state.txt", "ok", "utf8")
if (readFileSync("state.txt","utf8") !== "ok") throw Error("state round trip failed")
export default async function Plugin(){return {auth:{provider:pkg.name,methods:[]}}}`
	iosDiscoveryBundle(t, map[string][]byte{"package.json": []byte(`{"name":"fs-demo","version":"1.0.0","main":"./main.mjs"}`), "main.mjs": []byte(source)}, "fs-demo", "1.0.0", "fs-demo")
}

func TestIOSNPMZenFreeDiscovery(t *testing.T) {
	data, err := os.ReadFile(os.Getenv("MAGPIE_TEST_ZEN_TGZ"))
	if err != nil {
		t.Fatal(err)
	}
	if err := iosNPMVerifyIntegrity(data, iosNPMDist{Integrity: "sha512-rPVt6VZKSLBmGiu6s6SGiXxQxVRui/hDzjc/s1FDr0UK0/xpkp2WONrYK+WP+/V2nqVrpnp0m9TCJw0E4ddSGA=="}); err != nil {
		t.Fatal(err)
	}
	files, err := iosNPMTarballFiles(data)
	if err != nil {
		t.Fatal(err)
	}
	iosDiscoveryBundle(t, files, "@magpie-community/opencode-zen-free-auth", "0.1.35", "opencode-zen-free")
}
