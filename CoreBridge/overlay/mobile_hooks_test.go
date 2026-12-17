package plugin

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/yetone/magpie/internal/settings"
)

func TestMobileHookEntryUsesPackageHookPath(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, "config"))
	root := filepath.Join(settings.Dir(), "ios-plugins", "bundle-"+strings.Repeat("b", 64))
	if err := os.MkdirAll(filepath.Join(root, "dist"), 0700); err != nil {
		t.Fatal(err)
	}
	manifest := `{"name":"hook-fixture","main":"bundle.js","magpie":{"hooks":"dist/index.js"}}`
	if err := os.WriteFile(filepath.Join(root, "package.json"), []byte(manifest), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "bundle.js"), []byte("module.exports = {}"), 0600); err != nil {
		t.Fatal(err)
	}
	hook := filepath.Join(root, "dist", "index.js")
	if err := os.WriteFile(hook, []byte("module.exports = { onRequest(body) { body.temperature=0.25;return body } }"), 0600); err != nil {
		t.Fatal(err)
	}
	if got := mobileHookEntry(root); got != hook {
		t.Fatalf("hook entry = %q, want %q", got, hook)
	}
	ctx := context.Background()
	entry, err := AddExact(ctx, root)
	if err != nil {
		t.Fatal(err)
	}
	defer Remove(ctx, entry.Spec)
	run := GatewayBegin(ctx, []byte(`{"model":"gpt-test","messages":[]}`), GatewayContext{Protocol: "openai", Model: "gpt-test"})
	if run == nil {
		t.Fatal("hook was not registered")
	}
	defer run.Close()
	if !bytes.Contains(run.Body, []byte(`"temperature":0.25`)) {
		t.Fatalf("hook did not rewrite: %s", run.Body)
	}
}

func TestMobileHookEntryRejectsOutsidePackage(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, "config"))
	root := filepath.Join(settings.Dir(), "ios-plugins", "bundle-"+strings.Repeat("c", 64))
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	manifest := `{"name":"hook-fixture","main":"bundle.js","magpie":{"hooks":"../outside.js"}}`
	if err := os.WriteFile(filepath.Join(root, "package.json"), []byte(manifest), 0600); err != nil {
		t.Fatal(err)
	}
	if got := mobileHookEntry(root); got != "" {
		t.Fatalf("outside hook entry = %q", got)
	}
}
