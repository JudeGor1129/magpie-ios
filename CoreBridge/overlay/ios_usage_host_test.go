package main

import (
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/yetone/magpie/internal/gui"
	"github.com/yetone/magpie/internal/plugin"
)

func TestIOSWebsiteUsageOriginalZIP(t *testing.T) {
	prepareIOSPluginImportTest(t)
	t.Setenv("MAGPIE_IOS_GATEWAY", "1")
	raw, err := os.ReadFile("testdata/ChatGPT-Usage-1.1.0.zip")
	if err != nil {
		t.Fatal(err)
	}
	if fmt.Sprintf("%x", sha256.Sum256(raw)) != "23dac0bdca240fe4b52f76203bf8ba4526d46ae8f75d412c15ec249b6c65a059" {
		t.Fatal("wrong ZIP")
	}
	result, err := importIOSPluginBundle(raw)
	if err != nil || !result.Enabled {
		t.Fatalf("original plugin not enabled: %v", err)
	}
	root := result.Spec
	frame := gui.IOSUsageFrame(root)
	if !usageFrame(frame) || usageRoster(frame, false) != "[]" || usageFrame(frame+"x") || usageFrame(gui.IOSUsageFrame(root+"x")) {
		t.Fatal("unexpected frame trust")
	}
	if err := plugin.SetOff(root, true); err != nil || usageFrame(frame) {
		t.Fatalf("disabled page trusted: %v", err)
	}
	if err := plugin.SetOff(root, false); err != nil || !usageFrame(frame) {
		t.Fatalf("re-enable failed: %v", err)
	}
	file := filepath.Join(root, "page", "usage.js")
	if err := os.WriteFile(file, []byte("void 0"), 0600); err != nil {
		t.Fatal(err)
	}
	if usageFrame(frame) {
		t.Fatal("modified page trusted")
	}
	if err := plugin.Remove(context.Background(), root); err != nil {
		t.Fatal(err)
	}
	if usageFrame(frame) {
		t.Fatal("removed page trusted")
	}
}
