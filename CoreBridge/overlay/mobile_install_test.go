package plugin

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha512"
	"encoding/base64"
	"testing"
)

func TestIOSNPMVersionRangeSemantics(t *testing.T) {
	cases := []struct {
		version   string
		rangeText string
		matches   bool
	}{
		{"1.4.2", "1.x", true},
		{"1.2.9", "1.2", true},
		{"1.3.0", "1.2.x", false},
		{"0.2.8", "^0.2.3", true},
		{"0.3.0", "^0.2.3", false},
		{"1.4.0", ">1.2.x <2", true},
		{"1.2.9", "<=1.2.x", true},
		{"1.3.0", "<=1.2.x", false},
		{"1.2.5", "!=1.2.3", true},
		{"1.2.3", "!=1.2.3", false},
	}
	for _, item := range cases {
		if actual := iosNPMVersionMatches(item.version, item.rangeText); actual != item.matches {
			t.Errorf("%s against %s = %t, want %t", item.version, item.rangeText, actual, item.matches)
		}
	}
}

func TestIOSNPMDependencyAlias(t *testing.T) {
	name, constraint, err := iosNPMDependency("shortcut", "npm:@scope/real-package@^2.1.0")
	if err != nil {
		t.Fatal(err)
	}
	if name != "@scope/real-package" || constraint != "^2.1.0" {
		t.Fatalf("alias resolved as %s@%s", name, constraint)
	}
}

func TestIOSNPMTarballRejectsPackageEscape(t *testing.T) {
	var compressed bytes.Buffer
	writer := gzip.NewWriter(&compressed)
	archive := tar.NewWriter(writer)
	content := []byte("bad")
	if err := archive.WriteHeader(&tar.Header{Name: "package/../../escape", Mode: 0600, Size: int64(len(content)), Typeflag: tar.TypeReg}); err != nil {
		t.Fatal(err)
	}
	if _, err := archive.Write(content); err != nil {
		t.Fatal(err)
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := iosNPMTarballFiles(compressed.Bytes()); err == nil {
		t.Fatal("package path escape was accepted")
	}
}

func TestIOSNPMVerifiesRegistryIntegrity(t *testing.T) {
	data := []byte("verified npm package")
	digest := sha512.Sum512(data)
	dist := iosNPMDist{Integrity: "sha512-" + base64.StdEncoding.EncodeToString(digest[:])}
	if err := iosNPMVerifyIntegrity(data, dist); err != nil {
		t.Fatal(err)
	}
	if err := iosNPMVerifyIntegrity(append(data, '!'), dist); err == nil {
		t.Fatal("modified tarball passed integrity verification")
	}
}

func TestIOSNPMBundleDigestIncludesPackageIdentity(t *testing.T) {
	first := IOSPackageBundle{Name: "example", Version: "1.0.0", Files: map[string][]byte{"package.json": []byte(`{"name":"example","version":"1.0.0"}`)}}
	second := first
	second.Version = "1.0.1"
	if IOSNPMBundleDigest(first) == IOSNPMBundleDigest(second) {
		t.Fatal("version was omitted from bundle digest")
	}
}
