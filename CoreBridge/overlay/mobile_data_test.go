package plugin

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

func iosDataCall(vm *mobileVM, args ...string) string {
	value, err := vm.mobileDataIO(args[0], func(i int) string {
		if i >= len(args) {
			return ""
		}
		return args[i]
	})
	if err != nil {
		return err.Error()
	}
	return value.String()
}

func iosDataWant(t *testing.T, vm *mobileVM, want string, args ...string) {
	t.Helper()
	if got := iosDataCall(vm, args...); got != want {
		t.Fatalf("%s %q: got %.200q, want %.200q", args[0], args[1], got, want)
	}
}

func iosDataFixture(t *testing.T) (*mobileVM, string) {
	t.Helper()
	root := mobileProviderFixture(t, `export default function Plugin() { return {} }`)
	vm := &mobileVM{file: filepath.Join(root, "bundle.js"), bundleRoot: root, ctx: context.Background()}
	return vm, filepath.Join(filepath.Dir(root), fmt.Sprintf("data-%x", sha256.Sum256([]byte("package:fixture"))))
}

func TestIOSNPMNodeDataProtocol(t *testing.T) {
	for _, validation := range []bool{true, false} {
		t.Run(fmt.Sprintf("preflight=%t", validation), func(t *testing.T) {
			vm, dir := iosDataFixture(t)
			vm.validationOnly = validation
			check := func(want string, args ...string) {
				t.Helper()
				iosDataWant(t, vm, want, args...)
			}
			check("[]", "dataReaddir", ".")
			check("!FS:ENOENT", "dataWriteHex", "x/y", "01")
			check("!FS:ENOENT", "dataMkdir", "x/y", "0")
			check("", "dataMkdir", "x/y", "1")
			check("!FS:EEXIST", "dataMkdir", "x", "0")
			check("", "dataWriteHex", "x/.bin", "00ff")
			check("", "dataAppendHex", "x/.bin", "80e4b8ad")
			check("!FS:EINVAL", "dataWriteHex", "x/.bin", "0z")
			check("!FS:EEXIST", "dataWriteHex", "x/.bin", "11", "wx")
			check("00ff80e4b8ad", "dataReadHex", "x/.bin")
			var stat mobileDataEntry
			if json.Unmarshal([]byte(iosDataCall(vm, "dataStat", "x/.bin")), &stat) != nil || !stat.File || stat.Directory || stat.Size != 6 || !validation && stat.Mtime <= 0 {
				t.Fatalf("stat %+v", stat)
			}
			check(`[{"name":".bin","file":true,"dir":false},{"name":"y","file":false,"dir":true}]`, "dataReaddir", "x")
			check("!FS:ENOTDIR", "dataStat", "x/.bin/z")
			check("!FS:EISDIR", "dataUnlink", "x")
			check("!FS:EISDIR", "dataReadHex", "x")
			check("!FS:ENOTEMPTY", "dataRm", "x", "0", "1")
			check("!FS:EINVAL", "dataRename", "x", "x/y/z")
			check("", "dataRename", "x", "m")
			check("", "dataRename", "m/.bin", "m/y/file")
			check("00ff80e4b8ad", "dataReadHex", "m/y/file")
			check("", "dataUnlink", "m/y/file")
			check("", "dataRm", "m/y", "0", "0")
			check("", "dataMkdir", "m/y/z", "1")
			check("", "dataRm", "m", "1", "0")
			check("!FS:ENOENT", "dataRm", "m", "1", "0")
			check("", "dataRm", "m/y", "1", "1")
			check("[]", "dataReaddir", ".")
			if _, err := os.Lstat(dir); validation && !os.IsNotExist(err) {
				t.Fatalf("preflight touched disk: %v", err)
			}
		})
	}
}

func TestIOSNPMNodeDataBounds(t *testing.T) {
	vm := &mobileVM{validationOnly: true}
	for _, path := range []string{"", "..", "../sibling", "a//b", "./a", "a/../b", "a/", "/data/file", "a:b", "a\\b", "a\x00b", "\xff", strings.Repeat("界", 43), strings.Repeat("d/", 8) + "f"} {
		iosDataWant(t, vm, "!FS:EACCES", "dataWriteHex", path, "00")
		iosDataWant(t, vm, "!FS:EACCES", "dataRm", path, "1", "1")
	}
	iosDataWant(t, vm, "!FS:EROFS", "dataRm", ".", "1", "1")
	iosDataWant(t, vm, "", "dataMkdir", "a/b/c/d/e/f/g", "1")
	iosDataWant(t, vm, "", "dataMkdir", "x/y", "1")
	iosDataWant(t, vm, "!FS:EACCES", "dataRename", "x", "a/b/c/d/e/f/g/x")
	iosDataWant(t, vm, "!FS:EACCES", "dataRename", "x", "../x")
	file := "a/b/c/d/e/f/g/" + strings.Repeat("n", 128)
	iosDataWant(t, vm, "", "dataWriteHex", file, strings.Repeat("ab", mobileLimit))
	iosDataWant(t, vm, "!FS:EFBIG", "dataAppendHex", file, "01")
	iosDataWant(t, vm, "!FS:EFBIG", "dataWriteHex", file, strings.Repeat("00", mobileLimit+1))
	for i := 0; i < 21; i++ {
		iosDataWant(t, vm, "", "dataWriteHex", fmt.Sprintf("x/%d", i), "")
	}
	iosDataWant(t, vm, "!FS:ENOSPC", "dataMkdir", "p/q", "1")
	iosDataWant(t, vm, "!FS:ENOENT", "dataStat", "p")
	iosDataWant(t, vm, "", "dataMkdir", "p", "0")
	iosDataWant(t, vm, "!FS:ENOSPC", "dataWriteHex", "more", "01")
	iosDataWant(t, vm, "", "dataWriteHex", file, "ff")
}

func TestIOSNPMNodeDataIsolation(t *testing.T) {
	vm, dir := iosDataFixture(t)
	legacy := filepath.Join(filepath.Dir(dir), fmt.Sprintf("data-%x", sha256.Sum256([]byte(filepath.Base(vm.bundleRoot)))))
	if err := os.Mkdir(legacy, 0700); err != nil {
		t.Fatal(err)
	}
	iosWorkerFile(t, legacy, "state", "old")
	probe := &mobileVM{file: vm.file, bundleRoot: vm.bundleRoot, validationOnly: true}
	iosDataWant(t, probe, "!FS:ENOENT", "dataReadHex", "state")
	iosDataWant(t, probe, "", "dataWriteHex", "state", "ff")
	iosDataWant(t, vm, "6f6c64", "dataReadHex", "state")
	iosDataWant(t, vm, "", "dataMkdir", "cache", "0")
	iosDataWant(t, vm, "", "dataWriteHex", "cache/bin", "ff")
	for name, perm := range map[string]os.FileMode{".": 0700, "cache": 0700, "cache/bin": 0600} {
		if info, err := os.Lstat(filepath.Join(dir, name)); err != nil || info.Mode().Perm() != perm {
			t.Fatalf("%s permissions: %v %v", name, info, err)
		}
	}
	other := filepath.Join(filepath.Dir(dir), "bundle-"+strings.Repeat("b", 64))
	if err := os.Mkdir(other, 0700); err != nil {
		t.Fatal(err)
	}
	iosWorkerFile(t, other, "bundle.js", "module.exports = {}")
	iosWorkerFile(t, other, "package.json", `{"name":"other","main":"bundle.js"}`)
	second := &mobileVM{file: filepath.Join(other, "bundle.js"), bundleRoot: other}
	iosDataWant(t, second, "!FS:ENOENT", "dataReadHex", "state")
	iosDataWant(t, second, "", "dataWriteHex", "state", "00")
	iosDataWant(t, vm, "6f6c64", "dataReadHex", "state")
	iosWorkerFile(t, other, "package.json", `{"name":"fixture","main":"bundle.js"}`)
	iosDataWant(t, second, "ff", "dataReadHex", "cache/bin")
	iosDataWant(t, &mobileVM{file: filepath.Join(t.TempDir(), "untrusted.js")}, "!FS:EACCES", "dataWriteHex", "state", "00")
}

func TestIOSNPMNodeDataPackage(t *testing.T) {
	vm, dir := iosDataFixture(t)
	vm.worker = &iosWorker{owner: vm.bundleRoot}
	assets := filepath.Join(vm.bundleRoot, "assets")
	if err := os.MkdirAll(filepath.Join(assets, "nested"), 0700); err != nil {
		t.Fatal(err)
	}
	iosWorkerFile(t, assets, "raw", "original")
	if err := os.Symlink(t.TempDir(), filepath.Join(assets, "link")); err != nil {
		t.Fatal(err)
	}
	iosDataWant(t, vm, `[{"name":"nested","file":false,"dir":true},{"name":"raw","file":true,"dir":false}]`, "packageReaddir", "assets")
	iosDataWant(t, vm, "[]", "packageReaddir", "assets/nested")
	iosDataWant(t, vm, "!FS:EACCES", "packageReaddir", "assets/link")
	iosDataWant(t, vm, "!FS:ENOENT", "packageReaddir", "missing")
	iosDataWant(t, vm, "!FS:ENOTDIR", "packageReaddir", "assets/raw")
	iosDataWant(t, vm, "!FS:EACCES", "packageReaddir", "../")
	iosDataWant(t, vm, "!FS:EACCES", "dataReaddir", ".")
	iosDataWant(t, vm, "!FS:EACCES", "dataWriteHex", "x", "00")
	if _, err := os.Lstat(dir); !os.IsNotExist(err) {
		t.Fatalf("worker touched data: %v", err)
	}
}

func TestIOSNPMNodeDataUnsafeEntries(t *testing.T) {
	for _, kind := range []string{"symlink", "hardlink", "fifo", "root"} {
		t.Run(kind, func(t *testing.T) {
			vm, dir := iosDataFixture(t)
			outside := t.TempDir()
			iosWorkerFile(t, outside, "keep", "original")
			var err error
			if kind == "root" {
				err = os.Symlink(outside, dir)
			} else {
				iosDataWant(t, vm, "", "dataMkdir", "tree", "0")
				iosDataWant(t, vm, "", "dataWriteHex", "tree/first", "01")
				name := filepath.Join(dir, "tree", "bad")
				switch kind {
				case "symlink":
					err = os.Symlink(outside, name)
				case "hardlink":
					err = os.Link(filepath.Join(outside, "keep"), name)
				case "fifo":
					err = syscall.Mkfifo(name, 0600)
				}
			}
			if err != nil {
				t.Fatal(err)
			}
			iosDataWant(t, vm, "!FS:EACCES", "dataReadHex", "tree/bad")
			iosDataWant(t, vm, "!FS:EACCES", "dataWriteHex", "tree/bad/keep", "00")
			iosDataWant(t, vm, "!FS:EACCES", "dataRm", "tree", "1", "1")
			if kind != "root" {
				if _, err := os.Stat(filepath.Join(dir, "tree", "first")); err != nil {
					t.Fatal(err)
				}
			}
			if raw, err := os.ReadFile(filepath.Join(outside, "keep")); err != nil || string(raw) != "original" {
				t.Fatalf("outside file changed: %q %v", raw, err)
			}
		})
	}
}

func TestIOSNPMNodeDataConcurrentAppend(t *testing.T) {
	vm, _ := iosDataFixture(t)
	const n = 12
	results := make(chan string, n)
	for range n {
		go func() {
			peer := &mobileVM{file: vm.file, bundleRoot: vm.bundleRoot}
			results <- iosDataCall(peer, "dataAppendHex", "log", "80ff")
		}()
	}
	for range n {
		if got := <-results; got != "" {
			t.Errorf("append: %s", got)
		}
	}
	iosDataWant(t, vm, strings.Repeat("80ff", n), "dataReadHex", "log")
}
