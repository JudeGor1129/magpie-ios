package plugin

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"strings"
	"testing"
)

func TestIOSGitHubSpecParser(t *testing.T) {
	cases := []struct {
		spec       string
		owner      string
		repository string
		ref        string
	}{
		{"github:zerolost/plugin#main", "zerolost", "plugin", "main"},
		{"git+https://github.com/example/provider.git#feature/oauth", "example", "provider", "feature/oauth"},
		{"https://github.com/example/provider#v1.2.3", "example", "provider", "v1.2.3"},
	}
	for _, item := range cases {
		owner, repository, ref, err := parseIOSGitHubSpec(item.spec)
		if err != nil {
			t.Fatal(err)
		}
		if owner != item.owner || repository != item.repository || ref != item.ref {
			t.Fatalf("parsed %s as %s/%s#%s", item.spec, owner, repository, ref)
		}
	}
	if _, _, _, err := parseIOSGitHubSpec("https://example.invalid/owner/repository"); err == nil {
		t.Fatal("non-GitHub source was accepted")
	}
}

func TestIOSGitHubArchiveStripsSingleRoot(t *testing.T) {
	var compressed bytes.Buffer
	writer := gzip.NewWriter(&compressed)
	archive := tar.NewWriter(writer)
	if err := archive.WriteHeader(&tar.Header{Name: "repo-deadbeef/", Mode: 0700, Typeflag: tar.TypeDir}); err != nil {
		t.Fatal(err)
	}
	files := map[string]string{"repo-deadbeef/package.json": "{}", "repo-deadbeef/src/index.js": "export default 1"}
	for name, value := range files {
		content := []byte(value)
		if err := archive.WriteHeader(&tar.Header{Name: name, Mode: 0600, Size: int64(len(content)), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		if _, err := archive.Write(content); err != nil {
			t.Fatal(err)
		}
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	result, err := iosGitTarballFiles(compressed.Bytes())
	if err != nil {
		t.Fatal(err)
	}
	if string(result["package.json"]) != "{}" || string(result["src/index.js"]) != "export default 1" {
		t.Fatal("GitHub archive root was not normalized")
	}
}

func TestIOSGitHubArchiveRejectsSymlinks(t *testing.T) {
	var compressed bytes.Buffer
	writer := gzip.NewWriter(&compressed)
	archive := tar.NewWriter(writer)
	if err := archive.WriteHeader(&tar.Header{Name: "repo-deadbeef/escape", Mode: 0777, Typeflag: tar.TypeSymlink, Linkname: "../../outside"}); err != nil {
		t.Fatal(err)
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := iosGitTarballFiles(compressed.Bytes()); err == nil {
		t.Fatal("GitHub archive symlink was accepted")
	}
}

func TestIOSGitHubPackageNameResolvesRegisteredBundle(t *testing.T) {
	root := mobileProviderFixture(t, `export default function Plugin() { return {} }`)
	spec := "github:example/provider#main"
	if err := RegisterIOSGitPackage(spec, root, strings.Repeat("a", 40)); err != nil {
		t.Fatal(err)
	}
	if got := Name(spec); got != "fixture" {
		t.Fatalf("package name = %q", got)
	}
	if got := Target(spec); got != root {
		t.Fatalf("package target = %q", got)
	}
	if err := RemoveIOSPackage(spec); err != nil {
		t.Fatal(err)
	}
}
