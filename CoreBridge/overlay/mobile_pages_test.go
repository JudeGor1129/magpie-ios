package plugin

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestIOSNPMPageFingerprintDist(t *testing.T) {
	const name = "@magpie-community/page-fingerprint"
	const integrity = "sha512-BDLwfxSVxzv1UryMUDIulV8ZpkUm6ge4uJA75doDfl9zKnpZ/6kxPAAYRDcqF47D8D/haba02EqzzNrsw+ejqQ=="
	b, err := os.ReadFile(os.Getenv("MAGPIE_TEST_FINGERPRINT_TGZ"))
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/tgz/fingerprint.tgz":
			w.Write(b)
		case "/@fixture/page":
			fmt.Fprint(w, `{"dist-tags":{"latest":"1.0.0"},"versions":{"1.0.0":{"name":"@fixture/page","version":"1.0.0","dist":{"tarball":"https://example.org/a"}},"2.0.0":{}}}`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", home)
	t.Setenv("BUN_CONFIG_REGISTRY", srv.URL)
	orig, base, idx, at, ok := http.DefaultClient, distBase, distIdx, distAt, distOK
	defer func() { http.DefaultClient, distBase, distIdx, distAt, distOK = orig, base, idx, at, ok }()
	http.DefaultClient = srv.Client()
	distBase = srv.URL
	distAt = time.Now()
	distOK = true
	d := distPackage{Latest: "0.2.7", Versions: map[string]distVersion{"0.2.7": {File: "tgz/fingerprint.tgz", Integrity: integrity}}}
	distIdx = &distIndex{Packages: map[string]distPackage{name: d}}
	data, v, err := iosNPMResolveMetadata(context.Background(), "@fixture/page", "latest")
	if err != nil || v != "1.0.0" || !json.Valid(data) {
		t.Fatalf("packument: %s %v", v, err)
	}
	bundle, err := DownloadIOSPackage(context.Background(), name+"@latest")
	if err != nil {
		t.Fatal(err)
	}
	if bundle.Version != "0.2.7" || bundle.Name != name {
		t.Fatal(bundle.Name, bundle.Version)
	}
	verifyMobileFingerprint(t, bundle)
	d.Versions["0.2.7"] = distVersion{File: "tgz/fingerprint.tgz", Integrity: "sha512-invalid"}
	if _, err := DownloadIOSPackage(context.Background(), name+"@0.2.7"); err == nil {
		t.Fatal("bad digest accepted")
	}
}

func TestIOSNPMPageFingerprintOriginal(t *testing.T) {
	b, err := os.ReadFile(os.Getenv("MAGPIE_TEST_FINGERPRINT_ORIGINAL_TGZ"))
	if err != nil {
		t.Fatal(err)
	}
	if fmt.Sprintf("%x", sha256.Sum256(b)) != "57e9f2dd725494e59f71d28edebbeb43315fbcf10c6283c28979fa4b54b7bdc9" {
		t.Fatal("KaranocaVe release digest mismatch")
	}
	files, err := iosNPMTarballFiles(b)
	if err != nil {
		t.Fatal(err)
	}
	m := iosNPMManifestMap(files["package.json"])
	if iosNPMString(m["name"]) != "magpie-fingerprint" {
		t.Fatal("unexpected original identity")
	}
	verifyMobileFingerprint(t, IOSPackageBundle{Name: "magpie-fingerprint", Version: iosNPMString(m["version"]), Manifest: m, ManifestData: files["package.json"], Entry: iosNPMModuleEntry(m, files), Files: files})
}

func verifyMobileFingerprint(t *testing.T, b IOSPackageBundle) {
	t.Helper()
	root := t.TempDir()
	if err := BuildIOSPluginBundle(root, b, "magpie.generated.cjs"); err != nil {
		t.Fatal(err)
	}
	w, _ := Window(root)
	if w == nil || w.Page == nil || w.Page.Service == nil || len(w.Actions) == 0 {
		t.Fatal("missing page service or action")
	}
	if _, err := os.Stat(filepath.Join(root, "dist/ui/index.html")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, "magpie.generated.cjs")); !os.IsNotExist(err) {
		t.Fatal("service treated as provider")
	}
}

func TestIOSNPMDesktopServiceUnsupported(t *testing.T) {
	root := t.TempDir()
	b := IOSPackageBundle{Name: "magpie-gptfree", Version: "0.7.0", Entry: "index.mjs", Files: map[string][]byte{"index.mjs": []byte(`import "node:child_process"`)}}
	err := BuildIOSPluginBundle(root, b, "mobile.cjs")
	if err == nil || !strings.Contains(err.Error(), "远程实例") {
		t.Fatalf("desktop dependency: %v", err)
	}
	if entries, e := os.ReadDir(root); e != nil || len(entries) != 0 {
		t.Fatal("partial install")
	}
}
