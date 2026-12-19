package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/yetone/magpie/internal/gui"
	"github.com/yetone/magpie/internal/plugin"
	"github.com/yetone/magpie/internal/provider"
	"github.com/yetone/magpie/internal/settings"
)

const usageArchiveID = "28dfc9e16a0beb76bba9f95acc104b35c51da0093477d3e6baef0a0cd463cb81"
const usageInstalledID = "38fb7839790d06013ca73a91640aef3bddad03af6d8df6b1ab544b5cf116ef06"

func usageFrame(frame string) bool {
	base := filepath.Join(settings.Dir(), "ios-plugins")
	root := filepath.Join(base, "bundle-"+usageArchiveID)
	if frame != gui.IOSUsageFrame(root) {
		return false
	}
	for _, dir := range []string{base, root} {
		info, err := os.Lstat(dir)
		if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return false
		}
	}
	found := false
	catalog, err := plugin.IOSActiveCatalog()
	if err != nil {
		return false
	}
	for _, e := range catalog.Entries {
		if e.Spec == root && catalog.Resolve(e.Spec) == root {
			found = true
			break
		}
	}
	if !found {
		return false
	}
	digest, err := iosPluginBundleFingerprint(root)
	if err != nil || digest != usageInstalledID {
		return false
	}
	w, only := plugin.Window(root)
	return only && w != nil && w.Page != nil && w.Page.File == filepath.Join(root, "page", "index.html") && slices.Contains(w.Reads, "chatgpt:usage")
}

func usageRoster(frame string, list bool) string {
	if !strings.HasPrefix(frame, "/_magpie/plugin/") || !usageFrame(frame) {
		return ""
	}
	if !list {
		return "[]"
	}
	data, err := json.Marshal(provider.IOSUsageBindings())
	if err != nil || !usageFrame(frame) {
		return ""
	}
	return string(data)
}
